C=~/poco-scraper/runner/cookies.txt
U='https://www.youtube.com/watch?v=fvl5DhXNUOM'
echo "=== FULL verbose real download, complete tail (no filtering) ==="
yt-dlp -v --no-playlist --cookies "$C" --socket-timeout 30 \
  -f 'bv*[height<=720]+ba/b[height<=720]/b' --merge-output-format mp4 \
  -o '/tmp/fp.%(ext)s' "$U" > /tmp/fp.log 2>&1
echo "exit=$?"
echo "--- last 45 lines ---"
tail -45 /tmp/fp.log
echo "--- file? ---"; ls -la /tmp/fp.* 2>/dev/null
rm -f /tmp/fp.* 2>/dev/null
