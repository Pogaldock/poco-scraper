#!/data/data/com.termux/files/usr/bin/bash
# One-command clean restart of the Poco runner. On the phone just type:  poco
#   1. shows the last log lines (so we can see why it stopped)
#   2. kills every runner process (supervisor, loop, downloads, renders)
#   3. clears the single-instance locks
#   4. pulls the latest code
#   5. starts ONE fresh runner and checks it is alive
# Safe to run any time, any number of times. Never deletes data.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || { echo "can't find the runner folder"; exit 1; }
LOCK_BASE="$HOME/.poco-locks"
say(){ printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

if [ "${1:-}" = "status" ]; then   # poco status: look, don't touch
  echo "runner processes: $(pgrep -f 'runner/run.sh' | wc -l) (2 or more = running; each busy lane adds 1)"
  cat status/heartbeat.json 2>/dev/null | grep -E '"(ts|state|queue_depth|child_procs)"'
  tail -n 6 "$(ls -1t logs/run-*.log 2>/dev/null | head -1)" 2>/dev/null
  exit 0
fi

say "last log lines"
tail -n 15 "$(ls -1t logs/run-*.log 2>/dev/null | head -1)" 2>/dev/null || echo "(no log yet)"

say "stopping old runner"
# Patterns match only the runner's own processes, never this script
# (runner/restart.sh) and never your Termux shell.
n=$(pgrep -f 'runner/run.sh|process_video.sh|yt-dlp|ffmpeg' | wc -l)
pkill -9 -f 'runner/run.sh'    2>/dev/null
pkill -9 -f 'process_video.sh' 2>/dev/null
pkill -9 -f 'yt-dlp'           2>/dev/null
pkill -9 -f 'ffmpeg'           2>/dev/null
sleep 1
echo "stopped $n process(es)"

for l in supervisor loop; do
  rm -f "$LOCK_BASE/$l/pid"; rmdir "$LOCK_BASE/$l" 2>/dev/null
done

say "pulling latest code"
if timeout 90 git pull -q --rebase --autostash; then
  echo "up to date ($(git log -1 --format='%h %s' | cut -c1-60))"
else
  timeout 20 git rebase --abort 2>/dev/null
  echo "PULL FAILED. Starting anyway on the current code. What git says:"
  git status --short | head -8
fi

say "starting"
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock
nohup bash runner/run.sh </dev/null >> logs/boot.log 2>&1 &
sleep 15
sup=$(pgrep -f 'runner/run.sh' | wc -l)
if [ "$sup" -ge 2 ]; then
  echo "RUNNING (supervisor + loop up). You can close Termux."
elif [ "$sup" -eq 1 ]; then
  echo "STARTING (supervisor up, loop not yet). Check again in a minute with:  poco status"
else
  echo "NOT RUNNING. Last boot log:"; tail -n 8 logs/boot.log
fi
