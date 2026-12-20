set -u
ROOT=~/poco-scraper
URL="https://www.youtube.com/watch?v=fvl5DhXNUOM"   # test: Jenny Hoyos speed pizza
FPS="${FPS:-10}"; W="${W:-600}"; HOOK="${HOOK:-8}"; THRESH="${THRESH:-0.2}"
OUT="$ROOT/library/_densitytest"; rm -rf "$OUT"; mkdir -p "$OUT"
T="$(mktemp -d)"; cd "$T" || exit 1
echo "downloading..."
yt-dlp --no-playlist --no-warnings --retries 10 --fragment-retries 10 \
  --cookies "$ROOT/runner/cookies.txt" --sleep-requests 2 --min-sleep-interval 2 --max-sleep-interval 6 \
  -f 'bv*[height<=1080]+ba/b[height<=1080]/b' --merge-output-format mp4 -o 'v.%(ext)s' "$URL" >dl.log 2>&1 || true
V="$(ls v.mp4 v.mkv v.webm 2>/dev/null | head -1)"; [ -z "$V" ] && { echo NO_VIDEO; tail -4 dl.log; exit 1; }
FONT="$PREFIX/share/fonts/TTF/DejaVuSans.ttf"; [ -f "$FONT" ] || FONT=""
if [ -n "$FONT" ]; then D="drawtext=fontfile=$FONT:text='%{pts\\:hms}':x=6:y=6:fontsize=22:fontcolor=white:box=1:boxcolor=black@0.6"
else D="drawtext=text='%{pts\\:hms}':x=6:y=6:fontsize=22:fontcolor=white:box=1:boxcolor=black@0.6"; fi
# dense HOOK: first HOOK seconds at FPS fps
mkdir -p fh; ffmpeg -loglevel error -ss 0 -t "$HOOK" -i "$V" -vf "fps=$FPS,$D,scale=$W:-1" -q:v 3 fh/%05d.jpg
montage fh/*.jpg -tile 5x6 -geometry +2+2 -background '#111' "$OUT/HOOK_${FPS}fps_%d.jpg"
# full-video CUTS (every hard cut)
mkdir -p fc; ffmpeg -loglevel error -i "$V" -vf "select='gt(scene,$THRESH)',$D,scale=$W:-1" -fps_mode vfr -q:v 3 fc/%05d.jpg
NC=$(ls fc/*.jpg 2>/dev/null | wc -l | tr -d ' ')
[ "${NC:-0}" -gt 0 ] && montage fc/*.jpg -tile 5x6 -geometry +2+2 -background '#111' "$OUT/CUTS_%d.jpg"
echo "hook_frames=$(ls fh|wc -l) at ${FPS}fps/${W}w ; cuts=$NC (thresh $THRESH)"
ls -l "$OUT"
