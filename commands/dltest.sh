cd ~/poco-scraper/work 2>/dev/null || cd ~
echo "=== download test WITH pot token ==="
yt-dlp -v --cookies ~/poco-scraper/runner/cookies.txt --no-warnings \
  -f 'bv*[height<=1080]+ba/b' --merge-output-format mp4 -o 'z.%(ext)s' \
  "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | grep -iE 'pot token|PO Token Providers|\[download\]|error|100%|Destination|Merg' | tail -15
ls -la z.mp4 2>/dev/null && echo "DL_OK size:" && du -h z.mp4 2>/dev/null; [ -f z.mp4 ] && echo DL_OK || echo DL_NO
rm -f z.* 2>/dev/null
