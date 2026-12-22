# Install QuickJS (no upgrades of anything installed) and benchmark it against Node. Read-only for the pipeline.
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
export DEBIAN_FRONTEND=noninteractive
command -v qjs >/dev/null || timeout 200 apt-get install -y --no-upgrade -o Dpkg::Options::=--force-confold quickjs 2>&1 | tail -2
echo "qjs: $(command -v qjs) $(qjs --help 2>&1 | head -1)"
T="${TMPDIR:-$HOME}/qjs"; mkdir -p "$T"; U=https://www.youtube.com/watch?v=jNQXAC9IVRw
TIMEFORMAT='%R s wall, %U+%S s CPU'
b(){ echo "== $1"; { time timeout 150 yt-dlp -v --simulate $2 $(cookies_arg) -f 'bv*+ba/b' -S 'res:720,vcodec:h264' --print 'FORMAT %(format_id)s' "$U" > "$T/o.log" 2>&1; } 2>&1
     grep -E 'Solving JS|FORMAT|ERROR|challenge solving failed' "$T/o.log" | cut -c1-140; }
b "node run 1" "--js-runtimes node"; b "quickjs run 1" "--js-runtimes quickjs"
b "node run 2" "--js-runtimes node"; b "quickjs run 2" "--js-runtimes quickjs"
b "both enabled (which one wins?)" "--js-runtimes quickjs --js-runtimes node"
