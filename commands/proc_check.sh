#!/data/data/com.termux/files/usr/bin/bash
# Diagnostic: show the run.sh process tree so we can tell a healthy supervisor+body
# pair from a stale/duplicate loop. Prints pid, ppid, state, elapsed, short cmd.
for p in $(pgrep -f 'runner/run.sh'); do
  ps -o pid=,ppid=,stat=,etime= -p "$p" 2>/dev/null | tr -s ' ' | sed 's/^ //'
done
echo "--- move_progress ---"; cat "$(cd "$(dirname "$0")/.." && pwd)/status/move_progress.txt" 2>/dev/null
