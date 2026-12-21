#!/data/data/com.termux/files/usr/bin/bash
# Move source-video masters from the hidden repo videos/ dir into Gallery-visible
# shared storage. Move (not copy) so nothing duplicates. Self-limits to ~240s so it
# always finishes under run_commands' 300s cap and reports counts; re-run until
# left_in_videos=0. New videos already write straight to shared storage.
SH="$HOME/storage/shared/SymbiozeScrape"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
VID="$REPO/videos"
mkdir -p "$SH"
start=$(date +%s); n=0
if [ -d "$VID" ]; then
  for f in "$VID"/*; do
    [ -f "$f" ] || continue
    mv -f "$f" "$SH/" 2>/dev/null && n=$((n+1))
    [ $(( $(date +%s) - start )) -ge 240 ] && break
  done
fi
command -v termux-media-scan >/dev/null 2>&1 && termux-media-scan "$SH" >/dev/null 2>&1
echo "moved_this_run=$n left_in_videos=$(ls "$VID" 2>/dev/null | wc -l) in_shared=$(ls "$SH" 2>/dev/null | wc -l) shared_size=$(du -sh "$SH" 2>/dev/null | cut -f1)"
