set -u
ROOT=~/poco-scraper
OUT="$ROOT/library/_densitytest"
rm -rf "$OUT"; mkdir -p "$OUT"
T="$(mktemp -d)"; cd "$T" || exit 1
URL="https://www.youtube.com/watch?v=fvl5DhXNUOM"
echo "downloading test short (Jenny Hoyos speed pizza)..."
yt-dlp --no-playlist --no-warnings --retries 10 --fragment-retries 10 \
  --cookies "$ROOT/runner/cookies.txt" \
  --sleep-requests 2 --min-sleep-interval 2 --max-sleep-interval 6 \
  -f 'bv*[height<=1080]+ba/b[height<=1080]/b' --merge-output-format mp4 \
  -o 'v.%(ext)s' "$URL" >dl.log 2>&1 || true
V="$(ls v.mp4 v.mkv v.webm 2>/dev/null | head -1)"
[ -z "$V" ] && { echo "NO VIDEO"; tail -4 dl.log; exit 1; }
DUR=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$V" 2>/dev/null)
echo "video=$V dur=${DUR}s"
FONT="$PREFIX/share/fonts/TTF/DejaVuSans.ttf"; [ -f "$FONT" ] || FONT=""
if [ -n "$FONT" ]; then D="drawtext=fontfile=$FONT:text='%{pts\\:hms}':x=8:y=8:fontsize=24:fontcolor=white:box=1:boxcolor=black@0.6"
else D="drawtext=text='%{pts\\:hms}':x=8:y=8:fontsize=24:fontcolor=white:box=1:boxcolor=black@0.6"; fi
# current: 1f/2s, 360w
mkdir -p f0; ffmpeg -loglevel error -i "$V" -vf "fps=1/2,$D,scale=360:-1" -q:v 4 f0/%05d.jpg
montage f0/*.jpg -tile 5x6 -geometry +3+3 -background '#111' "$OUT/A_current_%d.jpg"
# dense: 1f/1s, 512w
mkdir -p f1; ffmpeg -loglevel error -i "$V" -vf "fps=1,$D,scale=512:-1" -q:v 3 f1/%05d.jpg
montage f1/*.jpg -tile 5x6 -geometry +3+3 -background '#111' "$OUT/B_dense_%d.jpg"
# cuts: one frame per hard cut, 512w
mkdir -p f2; ffmpeg -loglevel error -i "$V" -vf "select='gt(scene,0.3)',$D,scale=512:-1" -vsync vfr -q:v 3 f2/%05d.jpg
NC=$(ls f2/*.jpg 2>/dev/null | wc -l | tr -d ' ')
[ "${NC:-0}" -gt 0 ] && montage f2/*.jpg -tile 5x6 -geometry +3+3 -background '#111' "$OUT/C_cuts_%d.jpg"
# audio to validate the transcript fix end-to-end
ffmpeg -loglevel error -i "$V" -vn -ac 1 -ar 16000 -c:a libopus -b:a 24k "$OUT/audio.opus"
echo "frames: current=$(ls f0 2>/dev/null|wc -l) dense=$(ls f1 2>/dev/null|wc -l) cuts=$NC"
echo "sizes:"; ls -l "$OUT"
