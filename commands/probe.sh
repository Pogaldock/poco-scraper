echo "=== PO-token server ==="
curl -s -m 5 http://127.0.0.1:4416/ping && echo " <-- POT UP" || echo "POT DOWN"
echo "=== yt-dlp version ==="; yt-dlp --version 2>&1 | head -1
echo "=== one verbose attempt (cheap single format, no subs) ==="
yt-dlp -v --no-playlist --no-warnings \
  --cookies ~/poco-scraper/runner/cookies.txt \
  -f 'b[height<=720]/b' -o '/tmp/probe.%(ext)s' \
  'https://www.youtube.com/watch?v=dQw4w9WgXcQ' 2>&1 | \
  grep -iE 'PO Token Providers|sign in to confirm|not a bot|429|too many requests|HTTP Error|Requested format|nsig|player API|cookies|\[download\] Destination|100% of' | tail -22
ls -la /tmp/probe.* 2>/dev/null && echo "PROBE_OK" || echo "PROBE_NO_FILE"
rm -f /tmp/probe.* 2>/dev/null
