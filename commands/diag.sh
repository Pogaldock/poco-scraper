echo "=== yt-dlp version ==="; yt-dlp --version
echo "=== cookies lines ==="; wc -l ~/poco-scraper/runner/cookies.txt 2>/dev/null
echo "=== MODERN video formats (Rick Astley) ==="
yt-dlp --cookies ~/poco-scraper/runner/cookies.txt --no-warnings -F "https://www.youtube.com/watch?v=dQw4w9WgXcQ" 2>&1 | tail -22
echo "=== OLD video formats (me at the zoo) ==="
yt-dlp --cookies ~/poco-scraper/runner/cookies.txt --no-warnings -F "https://www.youtube.com/watch?v=jNQXAC9IVRw" 2>&1 | tail -10
