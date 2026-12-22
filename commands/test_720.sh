# Check what -S res:720 picks on one vertical Short and one horizontal video (no download)
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
for u in https://www.youtube.com/shorts/JuhkgUvfuYI https://www.youtube.com/watch?v=jNQXAC9IVRw; do
  timeout 120 yt-dlp --simulate --js-runtimes node $(cookies_arg) -f 'bv*+ba/b' -S 'res:720' --print '%(id)s -> %(format_id)s %(width)sx%(height)s' "$u" 2>&1 | tail -1
done
