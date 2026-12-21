# One-off: pull a public Instagram reel (no cookies), audio -> transcribe.yml, frame sheet for review
R="$(cd "$(dirname "$0")/.." && pwd)"
D="$R/adhoc/ig_DhOLVsIup6r"; mkdir -p "$D"
W="${TMPDIR:-$R}/igone"; mkdir -p "$W"
timeout -k 10 200 yt-dlp --no-progress -o "$W/v.%(ext)s" --write-info-json "https://www.instagram.com/reel/DhOLVsIup6r/" 2>&1 | tail -15
V=$(ls "$W"/v.* 2>/dev/null | grep -v json | head -1)
[ -z "$V" ] && { echo "NO VIDEO"; exit 1; }
ffprobe -v error -show_entries format=duration -of csv=p=0 "$V"
ffmpeg -nostdin -y -loglevel error -i "$V" -vn -c:a libopus -b:a 48k "$D/audio.opus"
ffmpeg -nostdin -y -loglevel error -i "$V" -vf "fps=2,scale=240:-2,tile=6x8" -frames:v 3 -q:v 4 "$D/sheet_%d.jpg"
python3 -c "import json;d=json.load(open('$W/v.info.json'));print(json.dumps({k:d.get(k) for k in ['uploader','channel','title','description','duration','like_count','view_count','track','artist']},ensure_ascii=False))" 2>&1 | head -c 2000
D2="$HOME/storage/shared/SymbiozeScrape/adhoc"; mkdir -p "$D2" 2>/dev/null; [ -d "$D2" ] && cp "$V" "$D2/ig_DhOLVsIup6r.mp4" && termux-media-scan "$D2/ig_DhOLVsIup6r.mp4" >/dev/null 2>&1
ls -la "$D"; rm -rf "$W"
