#!/data/data/com.termux/files/usr/bin/bash
# Shared helpers. Sourced by run.sh and process_video.sh.
# Design rule: this file (and the repo) must never receive personal data.
# Secrets live only in config.env (gitignored). Commits use an explicit
# whitelist of safe paths, never `git add -A`.

set -o pipefail

# FULLY NON-INTERACTIVE. No human is ever at this phone, so nothing may block
# waiting for terminal input -- a single y/n or credential prompt would deadlock
# the loop with no way to clear it. git must FAIL instead of prompting for creds
# or opening an editor; ffmpeg gets -nostdin -y; pushed commands get </dev/null.
export GIT_TERMINAL_PROMPT=0 GIT_EDITOR=true GIT_PAGER=cat GIT_ASKPASS=true
export DEBIAN_FRONTEND=noninteractive

# Lanes run a SNAPSHOT copy of the code (so a git pull can never change a script
# while bash is executing it); they pass the real repo root in POCO_ROOT.
ROOT="${POCO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
RUNNER="$ROOT/runner"
WORK="$ROOT/work"            # scratch, gitignored
mkdir -p "$WORK" "$ROOT/logs" "$ROOT/status" "$ROOT/library" \
         "$ROOT/queue/done" "$ROOT/commands/out"

# Load config
if [ -f "$RUNNER/config.env" ]; then
  set -a; . "$RUNNER/config.env"; set +a
else
  echo "FATAL: runner/config.env missing. Copy config.example.env and fill it in." >&2
  exit 1
fi

LOGFILE="$ROOT/logs/run-$(date -u +%Y%m%d).log"

log() {
  # Never log tokens or Drive paths. Callers pass sanitized messages only.
  local msg="[$(date -u +%H:%M:%S)]${POCO_LANE:+ [L$POCO_LANE]} $*"
  echo "$msg" | tee -a "$LOGFILE" >&2
}

# Write a sanitized heartbeat the whole world can read (public repo).
# Contains: state, current public video id, queue depth, last error text,
# disk free. NO ip, NO account, NO paths, NO topic.
# Dead-man's-switch: ping an external uptime monitor (healthchecks.io) alongside
# every heartbeat. The in-repo heartbeat.json cannot signal a reboot or a total
# phone death, because a dead node writes nothing; an external watcher that
# alerts when the pings STOP covers exactly that gap. HEALTHCHECK_URL lives only
# in config.env (gitignored) and is never committed to the public repo.
# Synchronous (no backgrounding, so it adds no orphan processes) and rate-limited
# so frequent heartbeats don't spam the endpoint. All failures are ignored.
ping_healthcheck() {
  [ -n "${HEALTHCHECK_URL:-}" ] || return 0
  local stamp="$RUNNER/state/hc_pinged" now last
  now=$(date +%s); last=$(cat "$stamp" 2>/dev/null || echo 0)
  [ $((now - last)) -lt "${HC_PING_GAP:-120}" ] && return 0
  mkdir -p "$RUNNER/state"
  curl -fsS -m "${CURL_TIMEOUT:-20}" "$HEALTHCHECK_URL" >/dev/null 2>&1 && echo "$now" > "$stamp"
}

heartbeat() {
  # Lanes never write into the git-tracked tree; only the coordinator publishes.
  [ -n "${POCO_LANE:-}" ] && return 0
  local state="$1" vid="${2:-}" err="${3:-}"
  local qd; qd=$(find "$ROOT/queue" -maxdepth 1 -name '*.json' 2>/dev/null | wc -l | tr -d ' ')
  local disk; disk=$(df -Pk "$ROOT" 2>/dev/null | awk 'NR==2{print int($4/1024)}')
  # Publish a tail of the live log (which itself is NOT tracked) for remote eyes.
  tail -n 60 "$LOGFILE" 2>/dev/null > "$ROOT/status/last_log.txt"
  # Flight-recorder fields: memory, CPU load, and live child-process count. The
  # child count is the key signal for the Android 12+ phantom-process killer,
  # which SIGKILLs a backgrounded app once its child processes exceed ~32 (or run
  # hot). Watching this climb tells us if we are near the limit -- no guessing.
  local mem_avail; mem_avail=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo 2>/dev/null)
  local load1; load1=$(cut -d' ' -f1 /proc/loadavg 2>/dev/null)
  local child_procs; child_procs=$(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' 2>/dev/null | wc -l | tr -d ' ')
  cat > "$ROOT/status/heartbeat.json" <<EOF
{
  "ts": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "state": "$state",
  "current_video_id": "$vid",
  "queue_depth": ${qd:-0},
  "last_error": $(printf '%s' "${err}" | python3 -c 'import json,sys; print(json.dumps(sys.stdin.read()))' 2>/dev/null || echo '""'),
  "disk_free_mb": ${disk:-0},
  "rate_gap_s": ${CUR_GAP:-0},
  "mem_avail_mb": ${mem_avail:-0},
  "load1": "${load1:-0}",
  "child_procs": ${child_procs:-0},
  "lanes_active": ${LANES_ACTIVE:-0},
  "lanes_max": ${MAX_LANES:-1},
  "attempts_last_hr": ${ATTEMPTS_HR:-0},
  "runner_version": "1"
}
EOF
  ping_healthcheck
}

ntfy() {
  # Optional phone push. Topic stays local; never committed.
  [ -z "${NTFY_TOPIC:-}" ] && return 0
  curl -s -m 10 -d "$1" "${NTFY_SERVER:-https://ntfy.sh}/${NTFY_TOPIC}" >/dev/null 2>&1 || true
}

# Optional cookies (beats YouTube's bot-check reliably). Gitignored, local only.
# MASTER = the file Rowan exports into the phone's Download folder. It is NEVER
# handed to yt-dlp: yt-dlp rewrites its cookie file after every run, and many runs
# sharing one file stripped the login cookies and got the session revoked
# (22 Dec 2026). Every run gets its own throwaway copy instead.
COOKIE_MASTER="${COOKIE_MASTER:-$HOME/storage/shared/Download/www.youtube.com_cookies.txt}"
COOKIE_DEAD="$RUNNER/state/cookies_dead"     # holds the master's mtime when YouTube rejected it
cookies_master() {
  # Newest cookie export in Download that holds YouTube cookies, whatever the
  # export app named it; else the configured path; else the legacy runner copy.
  local dl newest; dl="$(dirname "$COOKIE_MASTER")"
  newest="$(ls -1t "$dl"/*ookie*.txt 2>/dev/null | while read -r f; do grep -q 'youtube.com' "$f" 2>/dev/null && { echo "$f"; break; }; done)"
  if [ -n "$newest" ]; then echo "$newest"
  elif [ -f "$COOKIE_MASTER" ]; then echo "$COOKIE_MASTER"
  elif [ -f "$RUNNER/cookies.txt" ]; then echo "$RUNNER/cookies.txt"; fi
}
cookies_arg() {
  local m c; m="$(cookies_master)"; [ -n "$m" ] || return 0
  mkdir -p "$WORK/ck"; find "$WORK/ck" -type f -mmin +180 -delete 2>/dev/null
  c="$WORK/ck/c.$$.$RANDOM.txt"
  cp -f "$m" "$c" 2>/dev/null && chmod 600 "$c" && printf -- '--cookies %s' "$c"
}
# 0 = fine to download. 1 = the current master was rejected by YouTube and no
# newer file has arrived yet (dropping a new export in Download clears it).
cookies_ok() {
  local m d; m="$(cookies_master)"; [ -n "$m" ] || return 0
  d="$(cat "$COOKIE_DEAD" 2>/dev/null)"; [ -n "$d" ] || return 0
  if [ "$(stat -c %Y "$m" 2>/dev/null)" != "$d" ]; then rm -f "$COOKIE_DEAD"; log "new cookie file found; downloads resume"; return 0; fi
  return 1
}
mark_cookies_dead() {
  local m; m="$(cookies_master)"; [ -n "$m" ] || return 0
  mkdir -p "$RUNNER/state"; stat -c %Y "$m" > "$COOKIE_DEAD"
}

# Upload a file as an asset on the 'frames' GitHub Release (creating the release
# once). Echoes the public browser_download_url on success, nothing on failure.
# Never logs the token. Keeps big frame zips OFF the git tree so clones stay fast.
RELEASE_TAG="${RELEASE_TAG:-frames}"
upload_release_asset() {
  local file="$1" name="$2"
  [ -n "${GH_TOKEN:-}" ] && [ -n "${GH_REPO:-}" ] || { log "release: GH_TOKEN/GH_REPO missing"; return 1; }
  local api="https://api.github.com/repos/$GH_REPO"
  local auth="Authorization: Bearer $GH_TOKEN"
  local rid
  rid=$(curl -fsS --max-time "${CURL_TIMEOUT:-120}" -H "$auth" -H "Accept: application/vnd.github+json" \
        "$api/releases/tags/$RELEASE_TAG" 2>/dev/null \
        | python3 -c 'import json,sys;print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  if [ -z "$rid" ]; then
    rid=$(curl -fsS --max-time "${CURL_TIMEOUT:-120}" -XPOST -H "$auth" -H "Accept: application/vnd.github+json" "$api/releases" \
          -d "{\"tag_name\":\"$RELEASE_TAG\",\"name\":\"Dense frame packs\",\"body\":\"Per-video dense frame zips (public video frames, no personal data).\"}" \
          2>/dev/null | python3 -c 'import json,sys;print(json.load(sys.stdin).get("id",""))' 2>/dev/null)
  fi
  [ -z "$rid" ] && { log "release: could not get/create release"; return 1; }
  # overwrite an existing asset of the same name (re-scrape)
  local aid
  aid=$(curl -fsS --max-time "${CURL_TIMEOUT:-120}" -H "$auth" -H "Accept: application/vnd.github+json" \
        "$api/releases/$rid/assets?per_page=100" 2>/dev/null \
        | python3 -c "import json,sys;a=[x for x in json.load(sys.stdin) if x.get('name')=='$name'];print(a[0]['id'] if a else '')" 2>/dev/null)
  [ -n "$aid" ] && curl -fsS --max-time "${CURL_TIMEOUT:-120}" -XDELETE -H "$auth" "$api/releases/assets/$aid" >/dev/null 2>&1
  local url
  url=$(curl -fsS --max-time "${CURL_TIMEOUT:-120}" -XPOST -H "$auth" -H "Content-Type: application/zip" --data-binary @"$file" \
        "https://uploads.github.com/repos/$GH_REPO/releases/$rid/assets?name=$name" 2>/dev/null \
        | python3 -c 'import json,sys;print(json.load(sys.stdin).get("browser_download_url",""))' 2>/dev/null)
  [ -z "$url" ] && { log "release: upload failed for $name"; return 1; }
  echo "$url"
}

# Ensure the bgutil PO-token server is running (YouTube needs it for real formats).
# Self-healing: if the port isn't answering, (re)start it. Called before downloads.
ensure_pot() {
  curl -s -m 5 http://127.0.0.1:4416/ping >/dev/null 2>&1 && return 0
  local main="$HOME/bgutil/server/build/main.js"
  [ -f "$main" ] || { log "POT server not installed ($main missing)"; return 1; }
  log "POT server down; starting it"
  pkill -f 'bgutil.*main.js' 2>/dev/null
  setsid node "$main" >> "$ROOT/logs/pot_server.log" 2>&1 < /dev/null &
  sleep 4
  curl -s -m 5 http://127.0.0.1:4416/ping >/dev/null 2>&1 && log "POT server up" || log "POT server failed to start"
}

# Startup self-test: checks deps + probes YouTube reachability (metadata only,
# no download) and writes a plain verdict to status/selftest.json so health is
# knowable from the repo without reading logs.
# (maybe_dispatch_transcribe removed, L2: transcription now fires from the push
#  trigger on library/**/audio.opus; the API-dispatch path was dead code.)

# Keep yt-dlp current (YouTube breaks extraction ~weekly). Rate-limited to once
# per YTDLP_UPDATE_MIN_GAP so frequent restarts don't re-run pip every time.
maybe_update_ytdlp() {
  local stamp="$RUNNER/state/ytdlp_updated"; mkdir -p "$RUNNER/state"
  local now last; now=$(date +%s); last=$(cat "$stamp" 2>/dev/null || echo 0)
  [ $((now - last)) -lt "${YTDLP_UPDATE_MIN_GAP:-21600}" ] && return 0
  log "updating yt-dlp (pip -U --pre yt-dlp[default])"
  { timeout 300 python -m pip install -U --pre "yt-dlp[default]" 2>&1 \
    || timeout 300 pip install -U --pre "yt-dlp[default]" 2>&1; } | tail -2 >>"$LOGFILE"
  echo "$now" > "$stamp"; hash -r 2>/dev/null
}

selftest() {
  local deps_ok=1 missing=""
  # M8: dropped rclone (Drive upload is off; frames go via Releases) and montage
  # (the in-repo montage was removed, H2). Added the deps actually used.
  for b in git ffmpeg ffprobe python node yt-dlp; do
    command -v "$b" >/dev/null 2>&1 || { deps_ok=0; missing="$missing $b"; }
  done
  # Do NOT probe YouTube on every start by default — each probe is a request that
  # feeds the per-IP rate limit. Only probe when SELFTEST_PROBE=1 is set.
  local probe="skipped" perr=""
  if [ "${SELFTEST_PROBE:-0}" = "1" ] && command -v yt-dlp >/dev/null 2>&1; then
    if yt-dlp --no-warnings --js-runtimes node --skip-download $(cookies_arg) \
         --print "%(id)s" "https://www.youtube.com/watch?v=jNQXAC9IVRw" \
         >$WORK/poco_probe 2>$WORK/poco_probe_err; then
      probe="ok"
    elif grep -qiE '429|too many requests|sign in to confirm|not a bot' $WORK/poco_probe_err; then
      probe="bot_check_429"
    else
      probe="error"
    fi
    perr="$(tail -3 $WORK/poco_probe_err 2>/dev/null | tr '\n' ' ' | sed 's/[A-Za-z0-9_-]\{24,\}/[REDACTED]/g')"
  fi
  local cookies="no"; [ -n "$(cookies_master)" ] && cookies="yes"
  cat > "$ROOT/status/selftest.json" <<EOF
{
  "ts": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "deps_ok": $deps_ok,
  "missing_deps": "$(echo "$missing" | sed 's/^ *//')",
  "youtube_probe": "$probe",
  "probe_detail": $(printf '%s' "$perr" | python3 -c 'import json,sys;print(json.dumps(sys.stdin.read()))' 2>/dev/null || echo '""'),
  "cookies_present": "$cookies"
}
EOF
  log "selftest: deps_ok=$deps_ok youtube=$probe cookies=$cookies"
}

# Stage ONLY explicit safe paths, then commit. This whitelist is the leak guard:
# we never `git add -A` across the tree, so a stray secret file can't be swept in.
stage_and_commit() {
  cd "$ROOT" || return 1
  # status covers heartbeat.json + last_log.txt; library = artifacts;
  # queue/commands cover new items, consumption, done/ and out/.
  # NOTE: logs/ is intentionally NOT added (live log is gitignored).
  # Only paths that exist: one missing folder makes git refuse the WHOLE add
  # (found in the lanes simulation, 22 Dec 2026).
  git add -A -- $(ls -d status library queue commands adhoc 2>/dev/null) 2>/dev/null
  if ! git diff --cached --quiet; then
    git -c user.name="$GIT_USER_NAME" -c user.email="$GIT_USER_EMAIL" \
        commit -q -m "runner: update $(date -u +%H:%M:%SZ)" 2>>"$LOGFILE"
  fi
}

# One safe sync: commit local outputs, rebase remote (brings new queue items /
# commands that I pushed), then push. Phone writes library/status/logs/queue-done;
# I write queue/*.json and commands/*.sh — disjoint paths, so rebase won't conflict.
sync_repo() {
  cd "$ROOT" || return 1
  stage_and_commit
  # Hard-cap every network git call. A half-open connection (network there but
  # stalled) would otherwise block the loop forever with no error -- the most
  # likely cause of the 2026-12-21 silent freeze. On timeout/failure, just retry
  # next cycle; the data is safe locally until it pushes.
  if ! timeout "${GIT_TIMEOUT:-120}" git pull -q --rebase --autostash 2>>"$LOGFILE"; then
    log "pull failed/timed out; aborting any rebase, will retry next cycle"
    timeout 30 git rebase --abort 2>/dev/null
    return 1
  fi
  timeout "${GIT_TIMEOUT:-120}" git push -q 2>>"$LOGFILE" \
    || { sleep 5; timeout "${GIT_TIMEOUT:-120}" git push -q 2>>"$LOGFILE" || log "push failed (will retry next cycle)"; }
}
