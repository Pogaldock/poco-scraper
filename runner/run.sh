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
maybe_update_ytdlp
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

while true; do
  # re-read config each loop so pacing/backoff changes apply without a restart
  set -a; [ -f "$RUNNER/config.env" ] && . "$RUNNER/config.env" 2>/dev/null; set +a
  sync_repo
  # Auto-update: if I pushed new runner code, reload into it (no manual restart).
  if [ "$(code_sum)" != "$SELF_SUM" ]; then
    # Validate the pushed code BEFORE exec'ing into it. A syntax error in a push
    # would otherwise land on a dead script and kill the always-on node until a
    # manual reboot. If it fails the check, stay on the current (working) version
    # and alert; remember this sum so we don't re-nag every loop. A later fix
    # changes the sum again and re-triggers the check.
    if bash -n "$RUNNER/run.sh" 2>/dev/null && bash -n "$RUNNER/lib.sh" 2>/dev/null && bash -n "$RUNNER/process_video.sh" 2>/dev/null; then
      log "runner code updated; reloading"
      heartbeat "reloading"
      exec bash "$RUNNER/run.sh"
    else
      log "pushed runner code FAILED syntax check; staying on current version"
      ntfy "poco: pushed runner code has a syntax error; node kept the old version"
      SELF_SUM="$(code_sum)"
    fi
  fi
  run_commands
  # (transcribe now fires from the push trigger on audio.opus — no API dispatch needed)

  JOB="$(next_job)"
  # Downloads switch: if control/PAUSE_DOWNLOADS exists (committed to the repo),
  # the video queue is left untouched (nothing deleted, nothing processed) and the
  # node only runs commands/discovery. Delete the file to resume.
  DL_PAUSED=0
  if [ -f "$ROOT/control/PAUSE_DOWNLOADS" ]; then JOB=""; DL_PAUSED=1; fi
  NOW=$(date +%s)
  # Disk guard: never fill the phone. Pause downloads if free space is low.
  FREE_MB=$(df -Pk "$ROOT" 2>/dev/null | awk 'NR==2{print int($4/1024)}')
  if [ -n "$JOB" ] && [ "${FREE_MB:-999999}" -lt "${MIN_FREE_MB:-1500}" ]; then
    heartbeat "low-disk" "" "only ${FREE_MB}MB free; downloads paused"
    log "low disk (${FREE_MB}MB free); pausing downloads"
    sleep "${POLL_SECONDS:-30}"; continue
  fi
  if [ -n "$JOB" ] && ! cookies_ok; then
    heartbeat "cookies-expired" "" "YouTube login expired; waiting for a new export in Download"
    sleep "${POLL_SECONDS:-30}"; continue
  fi
  if [ -n "$JOB" ] && [ "$NOW" -ge "$COOLDOWN_UNTIL" ] && [ $((NOW - LAST_DL)) -ge "$CUR_GAP" ]; then
    URL="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("url",""))' "$JOB" 2>/dev/null)"
    CHAN="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("channel",""))' "$JOB" 2>/dev/null)"
    LIM="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("limit",10))' "$JOB" 2>/dev/null)"

    if [ -n "$CHAN" ]; then
      heartbeat "expanding-channel"
      if expand_channel "$CHAN" "$LIM"; then
        mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
      else
        log "channel $CHAN produced 0 jobs (transient fetch?); keeping it to retry"
        touch "$JOB" 2>/dev/null
      fi
    elif [ -n "$URL" ]; then
      ensure_pot   # token server must be up for YouTube to return real formats
      heartbeat "downloading" "$(basename "$JOB" .json)"
      record_attempt
      # Pace from the START of the download, not the end of rendering. The gap is
      # an anti-rate-limit spacing between DOWNLOADS; measuring it after the (now
      # single-pass, but still CPU-heavy) render used to add the render time on top
      # of the gap for no rate-limit benefit.
      LAST_DL=$(date +%s)
      # Hard outer cap so a job can NEVER linger: the per-stage timeouts bound the
      # download and render, but a finished job occasionally hung after them (e.g. a
      # slow fuse cp to shared storage), leaving an orphaned process_video.sh asleep
      # forever. -k force-kills if it ignores TERM. rc=124 falls through to requeue.
      timeout -k 60 "${JOB_MAX_SECONDS:-1800}" bash "$RUNNER/process_video.sh" "$URL"; rc=$?
      if [ "$rc" -eq 0 ]; then
        # Clean: speed up gently toward the floor.
        CUR_GAP=$(( CUR_GAP - GAP_STEP )); [ "$CUR_GAP" -lt "$MIN_GAP" ] && CUR_GAP="$MIN_GAP"; save_gap
        mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
        unset 'JOB_TRIES['"$(basename "$JOB")"']' 2>/dev/null; save_job_tries
        log "clean; gap->${CUR_GAP}s"
      elif [ "$rc" -eq 12 ]; then
        # Dead login: the job is fine, so it keeps its place and no try is counted.
        mark_cookies_dead
        log "downloads paused until a new cookie export is in Download"
        ntfy "poco: YouTube login cookies expired. Export new ones to Download/www.youtube.com_cookies.txt; downloads resume by themselves."
      elif [ "$rc" -eq 10 ] || [ "$rc" -eq 11 ]; then
        # No video. DEFAULT ASSUMPTION: this video is the problem, NOT an IP block.
        # Move the job along (the per-job cap handles a persistently bad one). Pause
        # the WHOLE queue only when a real rate-limit is actually plausible: a
        # no-video 429 AND >= RATE_LIMIT_HINT attempts in the last hour. Otherwise
        # keep going immediately -- no waiting for a problem that isn't happening.
        RECENT=$(recent_attempts)
        [ "$rc" -eq 11 ] && maybe_update_ytdlp
        if [ "$rc" -eq 10 ] && [ "${RECENT:-0}" -ge "${RATE_LIMIT_HINT:-250}" ]; then
          COOLDOWN_UNTIL=$(( $(date +%s) + ${BACKOFF_SECONDS:-300} ))
          log "no-video 429 AND ${RECENT} attempts/last-hr (>= ${RATE_LIMIT_HINT:-250}): real rate-limit plausible; pausing ${BACKOFF_SECONDS:-300}s"
          heartbeat "cooldown-429" "" "possible real rate limit; paused"
          ntfy "poco: possible real rate-limit (${RECENT}/hr); brief pause"
        else
          log "no-video (rc=$rc), only ${RECENT:-0} attempts/last-hr: this video's issue, not an IP block; moving on"
        fi
        requeue_or_shelve "$JOB" "no-video rc=$rc"
      else
        # Other (unclassified) failure: may be transient (DNS blip, a momentary
        # tool error, a format yt-dlp didn't flag). Give it the same capped retry
        # as 10/11 instead of losing it on the first failure; the per-job cap still
        # shelves a genuinely broken one after JOB_MAX_ATTEMPTS.
        requeue_or_shelve "$JOB" "error rc=$rc"
      fi
      heartbeat "idle"
      sync_repo
    else
      log "unreadable job $(basename "$JOB"); shelving"
      mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    fi
  else
    if [ "$DL_PAUSED" -eq 1 ]; then heartbeat "downloads-paused"; else heartbeat "idle"; fi
  fi

  # IDLE FIX (22 Dec 2026): after a video, the loop used to sleep the full poll
  # interval (30 s) before even looking at the queue, which was ~half the time per
  # short video. With work queued (and no pause/cooldown), wait only until the
  # anti-rate-limit spacing between download STARTS has passed (CUR_GAP, floor 12 s).
  if [ -n "$JOB" ] && [ "$DL_PAUSED" -eq 0 ] && [ "$(date +%s)" -ge "$COOLDOWN_UNTIL" ]; then
    WAIT=$(( CUR_GAP - ( $(date +%s) - LAST_DL ) ))
    [ "$WAIT" -lt 1 ] && WAIT=1
    [ "$WAIT" -gt "${POLL_SECONDS:-30}" ] && WAIT="${POLL_SECONDS:-30}"
    sleep "$WAIT"
  else
    sleep "${POLL_SECONDS:-30}"
  fi
done
