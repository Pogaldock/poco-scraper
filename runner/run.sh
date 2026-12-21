#!/data/data/com.termux/files/usr/bin/bash
# Main loop for the always-on phone node.
#   every POLL_SECONDS:  sync repo -> run any pushed commands -> heartbeat
#   paced by DOWNLOAD_GAP_SECONDS: take one queue job and process it
# Fails safe: a crash auto-restarts (see the termux-boot wrapper); a pushed
# command runs sandboxed and can never kill this loop.

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

log "runner starting (v1)"
heartbeat "starting"
LAST_DL=0
CONSEC_429=0       # consecutive 429s -> exponential cooldown so a hot IP cools
COOLDOWN_UNTIL=0   # after a 429 we pause DOWNLOADS until this time, but the
                   # loop keeps polling (self-update + commands stay responsive)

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
[ "$CUR_GAP" -lt "$MIN_GAP" ] 2>/dev/null && CUR_GAP="$MIN_GAP"
[ "$CUR_GAP" -gt "$MAX_GAP" ] 2>/dev/null && CUR_GAP="$MAX_GAP"
save_state() { printf 'CUR_GAP=%s\nCONSEC_429=%s\nCOOLDOWN_UNTIL=%s\n' "$CUR_GAP" "$CONSEC_429" "$COOLDOWN_UNTIL" > "$RATE_STATE"; }
save_gap() { save_state; }   # back-compat: persists gap + 429 streak + cooldown
save_state

# Per-job attempt cap so ONE bad video (deleted / private / age-gated / geo-blocked)
# can never block or infinitely retry the whole queue. A failing job goes to the
# BACK of the line; after JOB_MAX_ATTEMPTS it is shelved and the queue moves on.
declare -A JOB_TRIES
JOB_MAX_ATTEMPTS="${JOB_MAX_ATTEMPTS:-5}"
requeue_or_shelve() {   # $1=job path  $2=reason
  local b; b="$(basename "$1")"
  JOB_TRIES["$b"]=$(( ${JOB_TRIES["$b"]:-0} + 1 ))
  if [ "${JOB_TRIES["$b"]}" -ge "$JOB_MAX_ATTEMPTS" ]; then
    mv "$1" "$ROOT/queue/done/${b%.json}.failed.json" 2>/dev/null
    log "job $b failed ${JOB_TRIES["$b"]}x ($2); shelved so it can't block the queue"
  else
    touch "$1" 2>/dev/null   # ls -1tr is mtime order -> this moves to the back
    log "job $b: $2 (try ${JOB_TRIES["$b"]}/$JOB_MAX_ATTEMPTS); moved to back of queue"
  fi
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
      timeout 300 bash "$cmd" 2>&1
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
  # Enqueue latest N video URLs from a channel/handle as individual url jobs.
  local chan="$1" limit="${2:-10}"
  yt-dlp --flat-playlist --no-warnings --playlist-end "$limit" \
         --print "%(url)s" "$chan" 2>>"$LOGFILE" | while read -r u; do
    [ -z "$u" ] && continue
    local id; id="job_$(date -u +%s)_$RANDOM"
    printf '{"url": "%s"}\n' "$u" > "$ROOT/queue/$id.json"
  done
}

while true; do
  # re-read config each loop so pacing/backoff changes apply without a restart
  set -a; [ -f "$RUNNER/config.env" ] && . "$RUNNER/config.env" 2>/dev/null; set +a
  sync_repo
  # Auto-update: if I pushed new runner code, reload into it (no manual restart).
  if [ "$(code_sum)" != "$SELF_SUM" ]; then
    log "runner code updated; reloading"
    heartbeat "reloading"
    exec bash "$RUNNER/run.sh"
  fi
  run_commands

  JOB="$(next_job)"
  NOW=$(date +%s)
  # Disk guard: never fill the phone. Pause downloads if free space is low.
  FREE_MB=$(df -Pk "$ROOT" 2>/dev/null | awk 'NR==2{print int($4/1024)}')
  if [ -n "$JOB" ] && [ "${FREE_MB:-999999}" -lt "${MIN_FREE_MB:-1500}" ]; then
    heartbeat "low-disk" "" "only ${FREE_MB}MB free; downloads paused"
    log "low disk (${FREE_MB}MB free); pausing downloads"
    sleep "${POLL_SECONDS:-30}"; continue
  fi
  if [ -n "$JOB" ] && [ "$NOW" -ge "$COOLDOWN_UNTIL" ] && [ $((NOW - LAST_DL)) -ge "$CUR_GAP" ]; then
    URL="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("url",""))' "$JOB" 2>/dev/null)"
    CHAN="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("channel",""))' "$JOB" 2>/dev/null)"
    LIM="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("limit",10))' "$JOB" 2>/dev/null)"

    if [ -n "$CHAN" ]; then
      heartbeat "expanding-channel"
      expand_channel "$CHAN" "$LIM"
      mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    elif [ -n "$URL" ]; then
      ensure_pot   # token server must be up for YouTube to return real formats
      heartbeat "downloading" "$(basename "$JOB" .json)"
      bash "$RUNNER/process_video.sh" "$URL"; rc=$?
      if [ "$rc" -eq 10 ]; then
        # Back off HARD (multiplicative): double the gap, cool down. Loop stays
        # alive (self-update + commands still work); job stays queued to retry.
        CUR_GAP=$(( CUR_GAP * 2 )); [ "$CUR_GAP" -gt "$MAX_GAP" ] && CUR_GAP="$MAX_GAP"; save_gap
        # Exponential cooldown: 1st 429 = BACKOFF, then x2 each consecutive 429,
        # capped. A hot IP needs to actually cool, not be poked every 10 min.
        CONSEC_429=$(( CONSEC_429 + 1 ))
        COOL=$(( ${BACKOFF_SECONDS:-600} * (1 << (CONSEC_429 > 6 ? 6 : CONSEC_429 - 1)) ))
        MAXCOOL="${MAX_BACKOFF_SECONDS:-3600}"; [ "$COOL" -gt "$MAXCOOL" ] && COOL="$MAXCOOL"
        COOLDOWN_UNTIL=$(( $(date +%s) + COOL ))
        log "429/bot-check #$CONSEC_429; gap->${CUR_GAP}s, downloads paused ${COOL}s (job stays queued)"
        heartbeat "cooldown-429" "" "rate limited (#$CONSEC_429); paused ${COOL}s"
        ntfy "poco: rate-limited (#$CONSEC_429); cooling ${COOL}s"
        if [ "$CONSEC_429" -ge 3 ]; then
          log "IP looks rate-blocked by YouTube (>=3 in a row). These escalate and can last hours-to-days; constant retries make it worse. Best fix is a new IP: mobile data + airplane-mode toggle, or reset the home router. Leaving it to cool."
          ntfy "poco: IP looks blocked; may need an IP change (mobile data or router reset)"
          yt-dlp --rm-cache-dir >/dev/null 2>&1   # drop any expired cached tokens
        fi
        requeue_or_shelve "$JOB" "rate-limited"   # don't get stuck on one job
        save_state
        continue
      elif [ "$rc" -eq 11 ]; then
        # Extraction miss (client/SABR/nsig) — transient. Keep the job queued,
        # short pause, and try a yt-dlp update so the retry uses a fresh build.
        COOLDOWN_UNTIL=$(( $(date +%s) + ${MISS_COOLDOWN_SECONDS:-120} ))
        log "extraction miss; pause ${MISS_COOLDOWN_SECONDS:-120}s"
        heartbeat "extraction-miss" "" "format/SABR miss; retrying after update"
        maybe_update_ytdlp
        requeue_or_shelve "$JOB" "extraction miss"   # move on if this video is just bad
        save_state
        continue
      elif [ "$rc" -eq 0 ]; then
        # Clean run: speed up GENTLY (additive) toward the floor; reset 429 streak.
        CONSEC_429=0
        CUR_GAP=$(( CUR_GAP - GAP_STEP )); [ "$CUR_GAP" -lt "$MIN_GAP" ] && CUR_GAP="$MIN_GAP"; save_gap
        log "clean; gap->${CUR_GAP}s"
        mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
        LAST_DL=$(date +%s)
      else
        # Non-429 failure: shelve the job so it doesn't jam the queue.
        mv "$JOB" "$ROOT/queue/done/$(basename "$JOB" .json).failed.json" 2>/dev/null
        ntfy "poco: a video failed (non-429) — check logs"
      fi
      heartbeat "idle"
      sync_repo
    else
      log "unreadable job $(basename "$JOB"); shelving"
      mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    fi
  else
    heartbeat "idle"
  fi

  sleep "${POLL_SECONDS:-30}"
done
