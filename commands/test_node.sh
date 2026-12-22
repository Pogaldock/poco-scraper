# One request: does enabling Node as yt-dlp's JS runtime unlock formats?
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
echo "node: $(node --version 2>&1)  ejs: $(python -m pip show yt-dlp-ejs 2>/dev/null | grep -i ^version)"
T="${TMPDIR:-$HOME}/tn"; mkdir -p "$T"
timeout 150 yt-dlp -v --simulate --no-playlist --js-runtimes node $(cookies_arg) -f 'bv*[height<=1080]+ba/b' "https://www.youtube.com/watch?v=JuhkgUvfuYI" > "$T/l" 2>&1
grep -E 'JS runtime|JavaScript|challenge|ejs|Only images|ERROR|format\(s\)|Downloading [0-9]' "$T/l" | cut -c1-160 | head -10
grep -q ERROR "$T/l" && echo RESULT=FAIL || echo RESULT=OK
