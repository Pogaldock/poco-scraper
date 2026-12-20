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

# Self-update: checksum the runner's own code. After each sync, if the code
# changed on disk (I pushed a fix), re-exec so the new version takes over.
# This is why no future fix needs a manual restart.
code_sum() { cat "$RUNNER"/run.sh "$RUNNER"/lib.sh "$RUNNER"/process_video.sh 2>/dev/null | cksum | awk '{print $1}'; }
SELF_SUM="$(code_sum)"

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
  if [ -n "$JOB" ] && [ $((NOW - LAST_DL)) -ge "${DOWNLOAD_GAP_SECONDS:-90}" ]; then
    URL="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("url",""))' "$JOB" 2>/dev/null)"
    CHAN="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("channel",""))' "$JOB" 2>/dev/null)"
    LIM="$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("limit",10))' "$JOB" 2>/dev/null)"

    if [ -n "$CHAN" ]; then
      heartbeat "expanding-channel"
      expand_channel "$CHAN" "$LIM"
      mv "$JOB" "$ROOT/queue/done/" 2>/dev/null
    elif [ -n "$URL" ]; then
      heartbeat "downloading" "$(basename "$JOB" .json)"
      bash "$RUNNER/process_video.sh" "$URL"; rc=$?
      if [ "$rc" -eq 10 ]; then
        log "backing off ${BACKOFF_SECONDS:-3600}s after 429"
        heartbeat "backoff-429" "" "rate limited; sleeping"
        ntfy "poco: rate-limited, backing off"
        sync_repo
        sleep "${BACKOFF_SECONDS:-3600}"
        LAST_DL=$(date +%s)
        continue
      elif [ "$rc" -eq 0 ]; then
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
