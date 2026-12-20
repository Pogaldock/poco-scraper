cd ~/poco-scraper/work 2>/dev/null || cd ~
echo "=== runner's EXACT command, verbose ==="
yt-dlp -v --no-playlist --no-warnings --retries 10 --fragment-retries 10 \
  --cookies ~/poco-scraper/runner/cookies.txt \
  --sleep-requests 2 --min-sleep-interval 2 --max-sleep-interval 6 \
  --write-info-json --write-auto-subs --sub-langs 'en.*' --sub-format vtt \
  -f 'bv*[height<=1080]+ba/b[height<=1080]/b' --merge-output-format mp4 -o 'q.%(ext)s' \
  "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | \
  grep -iE 'PO Token Providers|sign in to confirm|429|too many|no video formats|requested format|\[download\] Destination|^ERROR|100% of' | tail -18
[ -f q.mp4 ] && echo "EXACT_OK" || echo "EXACT_NO"; rm -f q.* 2>/dev/null
