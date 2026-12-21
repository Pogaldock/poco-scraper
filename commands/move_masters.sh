#!/data/data/com.termux/files/usr/bin/bash
# One-shot: move existing source-video masters from the hidden repo videos/ dir
# into Gallery-visible shared storage. Move (not copy) so nothing is duplicated.
SH="$HOME/storage/shared/SymbiozeScrape"
REPO="$(cd "$(dirname "$0")/.." && pwd)"
VID="$REPO/videos"
mkdir -p "$SH"
n=0
if [ -d "$VID" ]; then
  for f in "$VID"/*; do
    [ -f "$f" ] || continue
    mv -f "$f" "$SH/" 2>/dev/null && n=$((n+1))
  done
fi
command -v termux-media-scan >/dev/null 2>&1 && termux-media-scan "$SH" >/dev/null 2>&1
left=$(ls "$VID" 2>/dev/null | wc -l)
echo "moved=$n files_in_SymbiozeScrape=$(ls "$SH" 2>/dev/null | wc -l) size=$(du -sh "$SH" 2>/dev/null | cut -f1) left_in_videos=$left"
