cd ~/poco-scraper/work 2>/dev/null || cd ~
echo "=== A) formats=missing_pot ==="
yt-dlp --cookies ~/poco-scraper/runner/cookies.txt --no-warnings \
  --extractor-args "youtube:formats=missing_pot" \
  -f 'bv*[height<=1080]+ba/b' --merge-output-format mp4 -o 'a.%(ext)s' \
  "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | grep -iE 'error|\[download\]|100%|dest|merg' | tail -8
ls -la a.mp4 2>/dev/null && echo "A_OK" || echo "A_NO"; rm -f a.* 2>/dev/null
echo "=== B) list what formats ARE offered ==="
yt-dlp --cookies ~/poco-scraper/runner/cookies.txt --no-warnings -F "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | grep -iE 'mp4|webm|m4a|audio|video only|^[0-9]' | head -15
