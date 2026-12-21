#!/data/data/com.termux/files/usr/bin/bash
# Move source-video masters into Gallery-visible shared storage. The copy is
# several GB cross-filesystem and overruns run_commands' 300s cap, so detach it
# (setsid+nohup) and let it run to completion, writing progress to a tracked file
# that syncs back. Move (not copy) so nothing duplicates. New videos already go
# straight to shared storage; this only relocates the existing backlog.
export SH="$HOME/storage/shared/SymbiozeScrape"
export REPO="$(cd "$(dirname "$0")/.." && pwd)"
export VID="$REPO/videos"
export PROG="$REPO/status/move_progress.txt"
mkdir -p "$SH"
setsid nohup bash -c '
  n=0
  for f in "$VID"/*; do
    [ -f "$f" ] || continue
    mv -f "$f" "$SH/" 2>/dev/null && n=$((n+1))
    [ $(( n % 20 )) -eq 0 ] && echo "moving moved=$n left=$(ls "$VID" 2>/dev/null | wc -l)" > "$PROG"
  done
  command -v termux-media-scan >/dev/null 2>&1 && termux-media-scan "$SH" >/dev/null 2>&1
  echo "COMPLETE moved=$n in_shared=$(ls "$SH" 2>/dev/null | wc -l) size=$(du -sh "$SH" 2>/dev/null | cut -f1) left=$(ls "$VID" 2>/dev/null | wc -l)" > "$PROG"
' >/dev/null 2>&1 &
echo "bg_move_launched run.sh_procs=$(pgrep -f 'runner/run.sh' | wc -l) left_now=$(ls "$VID" 2>/dev/null | wc -l) in_shared_now=$(ls "$SH" 2>/dev/null | wc -l)"
