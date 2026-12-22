#!/data/data/com.termux/files/usr/bin/bash
# Main loop for the always-on phone node.
#   every POLL_SECONDS:  sync repo -> run any pushed commands -> heartbeat
#   paced by DOWNLOAD_GAP_SECONDS: take one queue job and process it
# Fails safe: a crash auto-restarts (see the termux-boot wrapper); a pushed
# command runs sandboxed and can never kill this loop.

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# --- Single instance (22 Dec 2026) --------------------------------------------
# Root cause of every video being processed twice: nothing stopped a second
# supervisor or loop from running alongside the first. Each role (supervisor,
# loop) now holds a lock dir with its PID. mkdir is atomic, so only one process
# can create it; a stale lock (PID dead or not a run.sh) is taken over. A
# self-update `exec` keeps the same PID, so the holder keeps its lock.
LOCK_BASE="$HOME/.poco-locks"; mkdir -p "$LOCK_BASE"
lock_take() {   # $1 = lock name; returns 0 if this process now holds it
  local d="$LOCK_BASE/$1" p
  if mkdir "$d" 2>/dev/null; then echo $$ > "$d/pid"; return 0; fi
  p=$(cat "$d/pid" 2>/dev/null)
  [ "$p" = "$$" ] && return 0
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null && tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "run.sh"; then
    return 1
  fi
  echo $$ > "$d/pid"; return 0
}

# --- Self-supervision (so no one ever has to touch the phone) -----------------
# Launched bare, this process becomes a SUPERVISOR: it runs the real loop as a
# child, relaunches it if it ever exits or crashes, and force-kills it (so it
# relaunches) if the heartbeat goes stale -- i.e. a hang the per-op timeouts
# somehow missed. The real loop runs with POCO_SUPERVISED=1 and skips this block.
# A self-update `exec` keeps the same PID and the exported var, so it stays the
# supervised child and does NOT trigger a relaunch. Everything reads /dev/null so
# nothing can ever block on terminal input.
if [ -z "${POCO_SUPERVISED:-}" ]; then
  if ! lock_take supervisor; then
    echo "$(date -u +%FT%TZ) [supervisor] another supervisor is alive (pid $(cat "$LOCK_BASE/supervisor/pid")); exiting" >> "$ROOT/logs/boot.log" 2>/dev/null
    exit 0
  fi
  # A NEW supervisor always wins over an OLD orphaned loop. If the previous
  # supervisor died (killed by a manual restart, crash), its loop can be left
  # running stuck with no watchdog; without this, the new loop would see that
  # loop's lock, treat ITSELF as the duplicate and exit -> restarts never work.
  OLD_LOOP=$(cat "$LOCK_BASE/loop/pid" 2>/dev/null)
  if [ -n "$OLD_LOOP" ] && [ "$OLD_LOOP" != "$$" ] && kill -0 "$OLD_LOOP" 2>/dev/null \
     && tr '\0' ' ' < "/proc/$OLD_LOOP/cmdline" 2>/dev/null | grep -q "run.sh"; then
    echo "$(date -u +%FT%TZ) [supervisor] replacing orphaned loop $OLD_LOOP" >> "$ROOT/logs/boot.log" 2>/dev/null
    pkill -9 -P "$OLD_LOOP" 2>/dev/null; kill -9 "$OLD_LOOP" 2>/dev/null
    pkill -9 -f 'process_video.sh' 2>/dev/null; pkill -9 -f 'yt-dlp' 2>/dev/null; pkill -9 -f 'ffmpeg' 2>/dev/null
  fi
  rm -f "$LOCK_BASE/loop/pid"; rmdir "$LOCK_BASE/loop" 2>/dev/null
  export POCO_SUPERVISED=1
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock
  SUP_LOG="$ROOT/logs/boot.log"
  WD_MAX="${WATCHDOG_MAX_SECONDS:-1500}"   # > longest single stage (download cap)
  echo "$(date -u +%FT%TZ) [supervisor] up; watchdog=${WD_MAX}s" >> "$SUP_LOG"
  while true; do
    POCO_SUPERVISED=1 bash "$RUNNER/run.sh" </dev/null >> "$SUP_LOG" 2>&1 &
    BODY=$!
    while kill -0 "$BODY" 2>/dev/null; do
      sleep 60
      hb="$ROOT/status/heartbeat.json"; now=$(date +%s)
      mt=$(stat -c %Y "$hb" 2>/dev/null || echo "$now")
      if [ $(( now - mt )) -ge "$WD_MAX" ]; then
        echo "$(date -u +%FT%TZ) [supervisor] heartbeat stale $(( now - mt ))s; killing hung worker" >> "$SUP_LOG"
        pkill -9 -f 'process_video.sh' 2>/dev/null
        pkill -9 -f 'yt-dlp'          2>/dev/null
        pkill -9 -f 'ffmpeg'          2>/dev/null
        kill -9 "$BODY" 2>/dev/null
        break
      fi
    done
    wait "$BODY" 2>/dev/null
    echo "$(date -u +%FT%TZ) [supervisor] loop exited; relaunching in 5s" >> "$SUP_LOG"
    sleep 5
  done
  exit 0   # unreachable
fi
# --- end self-supervision; below runs only in the supervised loop -------------

if ! lock_take loop; then
  # A loop is already working. This one is the duplicate: stop it, and stop the
  # supervisor that launched it (only if that parent really is a run.sh), so it
  # doesn't relaunch a duplicate every 5 s.
  OTHER=$(cat "$LOCK_BASE/loop/pid" 2>/dev/null)
  log "duplicate runner loop (pid $$) found loop $OTHER already working; stopping this one"
  if tr '\0' ' ' < "/proc/$PPID/cmdline" 2>/dev/null | grep -q "run.sh"; then kill "$PPID" 2>/dev/null; fi
  exit 0
fi
# Keep the one-word restart command installed and current:  poco  /  poco status
install_poco_cmd() {
  local pre="${PREFIX:-/data/data/com.termux/files/usr}" want
  [ -d "$pre/bin" ] || return 0
  want="#!$pre/bin/bash
exec bash \"$RUNNER/restart.sh\" \"\$@\""
  [ "$(cat "$pre/bin/poco" 2>/dev/null)" = "$want" ] || { printf '%s\n' "$want" > "$pre/bin/poco" && chmod +x "$pre/bin/poco"; }
  # Home-screen button if the Termux:Widget app is installed (harmless otherwise)
  mkdir -p "$HOME/.shortcuts" 2>/dev/null && printf '%s\n' "$want" > "$HOME/.shortcuts/poco-restart" && chmod +x "$HOME/.shortcuts/poco-restart"
}
install_poco_cmd
log "runner starting (v1, single-instance)"
heartbeat "starting"
LAST_DL=0
COOLDOWN_UNTIL=0   # only set when a real rate-limit is plausible (see below); the
                   # loop keeps polling regardless (self-update + commands stay live)

# --- Adaptive download rate (AIMD) ------------------------------------------
# There is no fixed "safe" rate; it depends on this IP/account. So we probe for
# it: shave the gap after every clean download (speed up), double it on a 429 or
# bot-check (back off), and settle in a sawtooth just under the ceiling. The
# learned gap is persisted so a reboot/reload keeps what it found.
MIN_GAP="${MIN_GAP_SECONDS:-12}"     # floor (~300 videos/hr, YouTube's line)
MAX_GAP="${MAX_GAP_SECONDS:-300}"    # ceiling after repeated blocks
GAP_STEP="${GAP_STEP_SECONDS:-3}"    # speed-up per clean download
RATE_STATE="$RUNNER/state/rate.env"
mkdir -p "$RUNNER/state"
CUR_GAP="${START_GAP_SECONDS:-30}"
[ -f "$RATE_STATE" ] && . "$RATE_STATE" 2>/dev/null   # restore learned gap
COOLDOWN_UNTIL=0   # never inherit a stale cooldown from a previous run
[ "$CUR_GAP" -lt "$MIN_GAP" ] 2>/dev/null && CUR_GAP="$MIN_GAP"
# The gap only ever SHRINKS now (we removed 429 gap-ballooning), so a loaded value
# above the start is stale -> clamp it down so we don't crawl on an old cooldown.
[ "$CUR_GAP" -gt "${START_GAP_SECONDS:-30}" ] 2>/dev/null && CUR_GAP="${START_GAP_SECONDS:-30}"
save_gap() { echo "CUR_GAP=$CUR_GAP" > "$RATE_STATE"; }   # persist only the learned rate
save_gap

# Per-job attempt cap so ONE bad video (deleted / private / age-gated / geo-blocked)
# can never block or infinitely retry the whole queue. A failing job goes to the
# BACK of the line; after JOB_MAX_ATTEMPTS it is shelved and the queue moves on.
declare -A JOB_TRIES
JOB_MAX_ATTEMPTS="${JOB_MAX_ATTEMPTS:-5}"
# Persist the per-job attempt counts so a code-reload (exec) can't reset them and
# let a genuinely broken video retry forever across pushes.
JOB_TRIES_STATE="$RUNNER/state/job_tries"
mkdir -p "$RUNNER/state"
[ -f "$JOB_TRIES_STATE" ] && source "$JOB_TRIES_STATE" 2>/dev/null
save_job_tries() { declare -p JOB_TRIES > "$JOB_TRIES_STATE" 2>/dev/null; }
requeue_or_shelve() {   # $1=job path  $2=reason
  local b; b="$(basename "$1")"
  JOB_TRIES["$b"]=$(( ${JOB_TRIES["$b"]:-0} + 1 ))
  if [ "${JOB_TRIES["$b"]}" -ge "$JOB_MAX_ATTEMPTS" ]; then
    mv "$1" "$ROOT/queue/done/${b%.json}.failed.json" 2>/dev/null
    log "job $b failed ${JOB_TRIES["$b"]}x ($2); shelved so it can't block the queue"
    unset 'JOB_TRIES['"$b"']'
  else
    touch "$1" 2>/dev/null   # ls -1tr is mtime order -> this moves to the back
    log "job $b: $2 (try ${JOB_TRIES["$b"]}/$JOB_MAX_ATTEMPTS); moved to back of queue"
  fi
  save_job_tries
}

# Count download ATTEMPTS in the last hour. A real YouTube IP rate-limit is only
# plausible above ~RATE_LIMIT_HINT/hr; below that a failure is almost certainly the
# video itself, not the IP -- so we DON'T pause the whole queue for it.
DL_TIMES="$RUNNER/state/dl_times"
record_attempt() { date +%s >> "$DL_TIMES"; }
recent_attempts() {
  local cut=$(( $(date +%s) - 3600 ))
  [ -f "$DL_TIMES" ] || { echo 0; return; }
  awk -v c="$cut" '$1>=c' "$DL_TIMES" > "$DL_TIMES.t" 2>/dev/null && mv "$DL_TIMES.t" "$DL_TIMES"
  wc -l < "$DL_TIMES" | tr -d ' '
}

# Self-update: checksum the runner's own code. After each sync, if the code
# changed on disk (I pushed a fix), re-exec so the new version takes over.
# This is why no future fix needs a manual restart.
code_sum() { cat "$RUNNER"/run.sh "$RUNNER"/lib.sh "$RUNNER"/process_video.sh 2>/dev/null | cksum | awk '{print $1}'; }
SELF_SUM="$(code_sum)"

# Predictable-failure guards, set once at startup:
# 1) git identity, so a commit can never fail on "unknown committer".
git -C "$ROOT" config user.email "${GIT_USER_EMAIL:-poco-runner@users.noreply.github.com}" 2>/dev/null
git -C "$ROOT" config user.name  "${GIT_USER_NAME:-poco-runner}" 2>/dev/null
# 2) make sure the PO-token server is up (YouTube downloads need it).
ensure_pot
# 2b) keep yt-dlp current (rate-limited inside the helper).
ls "$WORK"/lanes/*/job >/dev/null 2>&1 || maybe_update_ytdlp   # never upgrade under running lanes
# 3) run the self-test and publish the verdict before entering the loop.
selftest
sync_repo

run_commands() {
  # I (remote) drop commands/<name>.sh; phone runs it, writes sanitized output
  # to commands/out/<name>.out, deletes the command. Never touches the loop.
  shopt -s nullglob
  for cmd in "$ROOT"/commands/*.sh; do
    local name; name="$(basename "$cmd" .sh)"
    log "running command: $name"
    {
      echo "# $(date -u +%FT%TZ)  $name"
      timeout 300 bash "$cmd" </dev/null 2>&1
      echo "# exit=$?"
    } | sed -e 's/[A-Za-z0-9_-]\{24,\}/[REDACTED]/g' > "$ROOT/commands/out/${name}.out"
    rm -f "$cmd"
  done
  shopt -u nullglob
}

next_job() {
  # Oldest queue/*.json (not in done/). Echo its path or empty.
  ls -1tr "$ROOT"/queue/*.json 2>/dev/null | head -1
}

expand_channel() {
  # Enqueue latest N videos from a channel as individual url jobs, keyed by video
  # id so a re-scrape SKIPS ones already queued or already in library/ (no wasted
  # re-downloads). Returns success only if it produced >=1 new job, so a transient
  # fetch failure does not silently consume the channel job. Timeout-capped, and
  # the read loop is a process-substitution (not a pipe) so the counter survives.
  local chan="$1" limit="${2:-10}" n=0 vid u
  while read -r vid u; do
    { [ -z "$vid" ] || [ -z "$u" ]; } && continue
    [ -d "$ROOT/library/$vid" ] && continue       # already scraped
    [ -f "$ROOT/queue/$vid.json" ] && continue     # already queued
    printf '{"url": "%s"}\n' "$u" > "$ROOT/queue/$vid.json" && n=$((n+1))
  done < <(timeout "${CHAN_TIMEOUT:-300}" yt-dlp --flat-playlist --no-warnings \
             --playlist-end "$limit" --print "%(id)s %(url)s" "$chan" 2>>"$LOGFILE")
  log "channel expand: +$n new jobs"
  [ "$n" -gt 0 ]
}

# =============================================================================
# PARALLEL LANES (22 Dec 2026). Up to MAX_LANES videos download/render at once.
# Design rules (each one is a failure we already hit -- see docs/poco-scraper-paper):
#  - one start at a time, >= CUR_GAP s apart, and never more than MAX_PER_HOUR
#    starts in any rolling hour (YouTube's guest line is ~300/h)
#  - each yt-dlp run gets its own cookie copy (cookies_arg); a dead login (rc 12)
#    stops ALL new starts until a newer export lands in Download
#  - lanes run a SNAPSHOT of the code, so a git pull never edits a running script
#  - lanes never write the git-tracked tree; the coordinator moves results into
#    library/ when a lane ends, so a pull/commit never sees a half-written video
#  - a job is claimed by moving it to queue/inflight/; a lane that dies without an
#    exit code puts its job back (no try counted); stray inflight files are requeued
#  - yt-dlp self-update and code reloads wait until no lane is running
# =============================================================================
MAX_LANES="${MAX_LANES:-4}"
LANES_DIR="$WORK/lanes"; mkdir -p "$LANES_DIR" "$ROOT/queue/inflight"
LAST_SYNC=0; LAST_HB=0; DRAIN=0; UPDATE_PENDING=0; LANES_ACTIVE=0; ATTEMPTS_HR=0

ytdlp_update_due() {
  local last; last=$(cat "$RUNNER/state/ytdlp_updated" 2>/dev/null || echo 0)
  [ $(( $(date +%s) - last )) -ge "${YTDLP_UPDATE_MIN_GAP:-21600}" ]
}

lane_alive() {   # $1 = lane dir; the lane is alive if its pid runs and is not too old
  local d="$1" pid st
  pid=$(cat "$d/pid" 2>/dev/null); st=$(cat "$d/start" 2>/dev/null || echo 0)
  [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null \
    && [ $(( $(date +%s) - st )) -lt $(( ${JOB_MAX_SECONDS:-1800} + 180 )) ]
}

publish_lane() {   # move a finished lane's results into the tracked tree
  local d="$1" v
  if [ -d "$d/pub/library" ]; then
    for v in "$d/pub/library"/*/; do
      [ -d "$v" ] || continue
      mkdir -p "$ROOT/library/$(basename "$v")"
      cp -a "$v". "$ROOT/library/$(basename "$v")/" 2>/dev/null
    done
  fi
  [ -f "$d/pub/last_error.txt" ] && mv -f "$d/pub/last_error.txt" "$ROOT/status/last_error.txt"
  [ -n "$d" ] && rm -rf "$d/pub"
}

handle_rc() {   # $1 = job path (back in queue/), $2 = exit code
  local JOB="$1" rc="$2" RECENT
  if [ "$rc" -eq 0 ]; then
    CUR_GAP=$(( CUR_GAP - GAP_STEP )); [ "$CUR_GAP" -lt "$MIN_GAP" ] && CUR_GAP="$MIN_GAP"; save_gap
    mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    unset 'JOB_TRIES['"$(basename "$JOB")"']' 2>/dev/null; save_job_tries
    log "clean; gap->${CUR_GAP}s"
  elif [ "$rc" -eq 12 ]; then
    # Dead login: the job is fine, it keeps its place and no try is counted.
    if cookies_ok; then
      mark_cookies_dead
      log "downloads paused until a new cookie export is in Download"
      ntfy "poco: YouTube login cookies expired. Export new ones to Download; downloads resume by themselves."
    fi
  elif [ "$rc" -eq 99 ]; then
    log "job $(basename "$JOB"): lane ended without an exit code (killed/crash); back in the queue, no try counted"
  elif [ "$rc" -eq 10 ] || [ "$rc" -eq 11 ]; then
    RECENT=$(recent_attempts)
    [ "$rc" -eq 11 ] && ytdlp_update_due && UPDATE_PENDING=1
    if [ "$rc" -eq 10 ] && [ "${RECENT:-0}" -ge "${RATE_LIMIT_HINT:-250}" ]; then
      COOLDOWN_UNTIL=$(( $(date +%s) + ${BACKOFF_SECONDS:-300} ))
      log "no-video 429 AND ${RECENT} attempts/last-hr: real rate-limit plausible; no new starts for ${BACKOFF_SECONDS:-300}s"
      ntfy "poco: possible real rate-limit (${RECENT}/hr); brief pause"
    else
      log "no-video (rc=$rc), ${RECENT:-0} attempts/last-hr: this video's issue; moving on"
    fi
    requeue_or_shelve "$JOB" "no-video rc=$rc"
  else
    requeue_or_shelve "$JOB" "error rc=$rc"
  fi
}

reap_lanes() {   # handle every finished/dead lane; sets LANES_ACTIVE and REAPED
  local n d inflight job rc
  LANES_ACTIVE=0; REAPED=0
  for d in "$LANES_DIR"/*/; do
    d="${d%/}"; [ -f "$d/job" ] || continue
    if [ -f "$d/rc" ]; then rc=$(cat "$d/rc")
    elif lane_alive "$d"; then LANES_ACTIVE=$((LANES_ACTIVE+1)); continue
    else rc=99; fi
    inflight=$(cat "$d/job"); job="$ROOT/queue/$(basename "$inflight")"
    publish_lane "$d"
    rm -f "$d/job" "$d/rc" "$d/pid" "$d/start"
    if [ -f "$inflight" ]; then mv "$inflight" "$job"; handle_rc "$job" "${rc:-99}"; fi
    REAPED=1
  done
  [ "$REAPED" = 1 ] && sweep_scratch
}

launch_lane() {   # $1 = lane number, $2 = job path in queue/, $3 = url
  local n="$1" JOB="$2" URL="$3" d="$LANES_DIR/$1" inflight
  mkdir -p "$d/code"; [ -n "$d" ] && rm -rf "$d/pub"
  cp -f "$RUNNER/process_video.sh" "$RUNNER/lib.sh" "$d/code/" || return 1
  inflight="$ROOT/queue/inflight/$(basename "$JOB")"
  mv "$JOB" "$inflight" || return 1
  rm -f "$d/rc" "$d/rc.tmp"; echo "$inflight" > "$d/job"; date +%s > "$d/start"
  ( POCO_LANE="$n" POCO_PUB="$d/pub" POCO_ROOT="$ROOT" \
      timeout -k 60 "${JOB_MAX_SECONDS:-1800}" bash "$d/code/process_video.sh" "$URL" </dev/null
    echo $? > "$d/rc.tmp"; mv -f "$d/rc.tmp" "$d/rc" ) &
  echo $! > "$d/pid"
  log "lane $n: start $(basename "$JOB" .json)"
}

sweep_scratch() {   # remove job scratch dirs whose process is gone (a killed job can't clean up)
  local d p
  for d in "$WORK"/[0-9]*/; do
    [ -d "$d" ] || continue; p=$(basename "$d")
    kill -0 "$p" 2>/dev/null || { [ -n "$p" ] && rm -rf "$WORK/$p"; }
  done
}

# ---- Black box (22 Dec 2026): a killed app can't log its own death, so record the
# lead-up. Every BLACKBOX_SECONDS: free memory, swap, lanes, and memory (RSS, MB) per
# process kind. Local only (logs/ is gitignored); the tail is published on each start.
BLACKBOX="$ROOT/logs/blackbox.log"; LAST_BB=0
blackbox() {
  [ $(( $(date +%s) - LAST_BB )) -ge "${BLACKBOX_SECONDS:-5}" ] || return 0
  LAST_BB=$(date +%s)
  local mem swap procs
  mem=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
  swap=$(awk '/SwapFree/{f=$2} /SwapTotal/{t=$2} END{print int((t-f)/1024)}' /proc/meminfo 2>/dev/null)
  procs=$(for d in /proc/[0-9]*; do
            n=$(cat "$d/comm" 2>/dev/null) || continue
            r=$(awk '/VmRSS/{print $2}' "$d/status" 2>/dev/null); [ -n "$r" ] && echo "$n $r"
          done | awk '{k=$1; if(k~/python|yt-dlp/)k="ytdlp"; else if(k~/node/)k="node"; else if(k~/ffmpeg|ffprobe/)k="ffmpeg"; else if(k~/git/)k="git"; else if(k~/bash/)k="bash"; else k="other";
                       s[k]+=$2; c[k]++} END{for(k in s) printf "%s=%dx%dMB ", k, c[k], s[k]/1024}')
  echo "$(date -u +%FT%TZ) mem_free=${mem}MB swap_used=${swap}MB lanes=${LANES_ACTIVE:-0} $procs" >> "$BLACKBOX"
  if [ "$(wc -l < "$BLACKBOX")" -gt 20000 ]; then tail -n 10000 "$BLACKBOX" > "$BLACKBOX.tmp" && mv -f "$BLACKBOX.tmp" "$BLACKBOX"; fi
}

free_lane() { local n; for n in $(seq 1 "$MAX_LANES"); do [ -f "$LANES_DIR/$n/job" ] || { echo "$n"; return; }; done; }

sweep_scratch
# Publish the black box's last minutes before this start (i.e. what led up to any death).
[ -f "$BLACKBOX" ] && { echo "# last 200 black-box lines before start at $(date -u +%FT%TZ)"; tail -n 200 "$BLACKBOX"; } > "$ROOT/status/blackbox_last.txt"
# Startup: put back any claimed job no lane owns (left by a crash between steps).
for f in "$ROOT"/queue/inflight/*.json; do
  [ -f "$f" ] || continue
  grep -qsF "$f" "$LANES_DIR"/*/job || { mv "$f" "$ROOT/queue/" && log "requeued orphaned in-flight job $(basename "$f")"; }
done

while true; do
  set -a; [ -f "$RUNNER/config.env" ] && . "$RUNNER/config.env" 2>/dev/null; set +a
  MIN_GAP="${MIN_GAP_SECONDS:-12}"   # re-read live, so pacing changes need no restart
  [ "$CUR_GAP" -lt "$MIN_GAP" ] && CUR_GAP="$MIN_GAP"
  reap_lanes
  blackbox
  NOW=$(date +%s)
  if [ $((NOW - LAST_SYNC)) -ge "${SYNC_SECONDS:-20}" ] || { [ "$REAPED" = 1 ] && [ $((NOW - LAST_SYNC)) -ge 5 ]; }; then
    sync_repo; LAST_SYNC=$(date +%s)
  fi
  # Self-update: validated, and only once no lane is running (drain first).
  if [ "$(code_sum)" != "$SELF_SUM" ]; then
    if bash -n "$RUNNER/run.sh" 2>/dev/null && bash -n "$RUNNER/lib.sh" 2>/dev/null && bash -n "$RUNNER/process_video.sh" 2>/dev/null; then
      if [ "$LANES_ACTIVE" -eq 0 ]; then
        log "runner code updated; reloading"; heartbeat "reloading"
        exec bash "$RUNNER/run.sh"
      elif [ "$DRAIN" -eq 0 ]; then
        DRAIN=1; log "runner code updated; no new starts until the $LANES_ACTIVE running lane(s) finish, then reload"
      fi
    else
      log "pushed runner code FAILED syntax check; staying on current version"
      ntfy "poco: pushed runner code has a syntax error; node kept the old version"
      SELF_SUM="$(code_sum)"
    fi
  fi
  run_commands
  if [ "$UPDATE_PENDING" -eq 1 ] && [ "$LANES_ACTIVE" -eq 0 ]; then maybe_update_ytdlp; UPDATE_PENDING=0; fi

  JOB="$(next_job)"
  STATE="idle"; WHY=""
  DL_PAUSED=0; [ -f "$ROOT/control/PAUSE_DOWNLOADS" ] && { DL_PAUSED=1; STATE="downloads-paused"; }
  FREE_MB=$(df -Pk "$ROOT" 2>/dev/null | awk 'NR==2{print int($4/1024)}')
  MEM_MB=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
  ATTEMPTS_HR=$(recent_attempts)
  CAN_START=1
  if [ -z "$JOB" ] || [ "$DL_PAUSED" -eq 1 ]; then CAN_START=0
  elif [ "${FREE_MB:-999999}" -lt "${MIN_FREE_MB:-1500}" ]; then CAN_START=0; STATE="low-disk"; WHY="only ${FREE_MB}MB free"
  elif ! cookies_ok; then CAN_START=0; STATE="cookies-expired"; WHY="YouTube login expired; waiting for a new export in Download"
  elif [ "$DRAIN" -eq 1 ] || [ "$UPDATE_PENDING" -eq 1 ]; then CAN_START=0; STATE="draining"
  elif [ "$NOW" -lt "$COOLDOWN_UNTIL" ]; then CAN_START=0; STATE="cooldown-429"
  elif [ "${ATTEMPTS_HR:-0}" -ge "${MAX_PER_HOUR:-270}" ]; then CAN_START=0; STATE="hourly-cap"
  elif [ $((NOW - LAST_DL)) -lt "$CUR_GAP" ]; then CAN_START=0
  elif [ "${MEM_MB:-9999}" -lt "${MIN_MEM_MB:-600}" ]; then CAN_START=0; WHY="low memory (${MEM_MB}MB); waiting"
  fi
  LANE="$(free_lane)"; [ -z "$LANE" ] && CAN_START=0

  if [ "$CAN_START" -eq 1 ]; then
    URL="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("url",""))' "$JOB" 2>/dev/null)"
    CHAN="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("channel",""))' "$JOB" 2>/dev/null)"
    LIM="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("limit",10))' "$JOB" 2>/dev/null)"
    if [ -n "$CHAN" ]; then
      heartbeat "expanding-channel"
      if expand_channel "$CHAN" "$LIM"; then mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
      else log "channel $CHAN produced 0 jobs (transient fetch?); keeping it to retry"; touch "$JOB" 2>/dev/null; fi
    elif [ -n "$URL" ]; then
      ensure_pot
      record_attempt; LAST_DL=$(date +%s)
      launch_lane "$LANE" "$JOB" "$URL" && LANES_ACTIVE=$((LANES_ACTIVE+1))
    else
      log "unreadable job $(basename "$JOB"); shelving"; mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    fi
  fi

  [ "$LANES_ACTIVE" -gt 0 ] && [ "$STATE" = "idle" ] && STATE="downloading"
  if [ $(( $(date +%s) - LAST_HB )) -ge "${HB_SECONDS:-15}" ] || [ "$REAPED" = 1 ]; then
    heartbeat "$STATE" "" "$WHY"; LAST_HB=$(date +%s)
  fi
  if [ "$LANES_ACTIVE" -gt 0 ] || { [ -n "$JOB" ] && [ "$STATE" = "idle" ]; }; then sleep "${LANE_POLL_SECONDS:-2}"
  else sleep "${POLL_SECONDS:-30}"; fi
done
