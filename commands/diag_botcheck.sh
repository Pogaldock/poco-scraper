# Read-only diagnosis of the bot-check wall. 2 YouTube requests total.
cd "$(dirname "$0")/.." || exit 1
T="${TMPDIR:-$HOME}/diagbc"; mkdir -p "$T"
echo "== yt-dlp $(yt-dlp --version 2>&1)"
echo "== PO token server (bgutil on 4416)"
echo "procs: $(pgrep -f bgutil | wc -l)   http: $(curl -s -m 5 -o /dev/null -w '%{http_code}' http://127.0.0.1:4416/ 2>&1)"
echo "== cookies.txt (names only, never values)"
C=runner/cookies.txt
if [ -f "$C" ]; then
  echo "bytes: $(wc -c < "$C")  lines: $(wc -l < "$C")  modified: $(date -u -r "$C" +%FT%TZ)"
  echo "youtube lines: $(grep -c 'youtube.com' "$C")"
  for k in SID HSID SSID APISID SAPISID __Secure-1PSID __Secure-3PSID LOGIN_INFO __Secure-1PSIDTS __Secure-3PSIDTS; do
    printf '%s:%s ' "$k" "$(awk -F'\t' -v k="$k" '$6==k' "$C" | wc -l)"; done; echo
  echo "malformed lines: $(grep -v '^#' "$C" | grep -v '^$' | awk -F'\t' 'NF!=7' | wc -l)"
else echo "MISSING"; fi
URL="https://www.youtube.com/watch?v=jNQXAC9IVRw"
echo "== test A: WITH cookies (on a copy, so the real file is not rewritten)"
cp -f "$C" "$T/c.txt" 2>/dev/null
timeout 120 yt-dlp -v --simulate --no-playlist --cookies "$T/c.txt" "$URL" > "$T/a.log" 2>&1
grep -E 'PO Token Providers|account cookies|player API|Sign in|ERROR|WARNING' "$T/a.log" | cut -c1-160 | head -12
echo "== test B: WITHOUT cookies"
timeout 120 yt-dlp -v --simulate --no-playlist "$URL" > "$T/b.log" 2>&1
grep -E 'PO Token Providers|player API|Sign in|ERROR|WARNING' "$T/b.log" | cut -c1-160 | head -12
echo "== processes now: runner $(pgrep -f runner/run.sh | wc -l), yt-dlp $(pgrep -f yt-dlp | wc -l)"
