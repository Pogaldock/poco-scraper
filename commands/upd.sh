echo "=== updating yt-dlp to nightly ==="
pip install -q -U --pre "yt-dlp[default]" 2>&1 | tail -2
echo "new version:"; yt-dlp --version
echo "=== download test (modern, real selector) ==="
cd ~/poco-scraper/work 2>/dev/null || cd ~
yt-dlp --cookies ~/poco-scraper/runner/cookies.txt --no-warnings \
  -f 'bv*[height<=1080]+ba/b[height<=1080]/b' --merge-output-format mp4 \
  -o 't.%(ext)s' "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | grep -iE 'error|download|merg|dest|100%' | tail -12
echo "=== result ==="; ls -la t.mp4 2>/dev/null && echo "DOWNLOAD_OK" || echo "NO_FILE"; rm -f t.* 2>/dev/null
