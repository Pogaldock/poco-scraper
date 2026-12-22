# Decode benchmark v2: CPU seconds per decode (bash time, no bc). Same Short, 720p.
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
T="${TMPDIR:-$HOME}/bench"; mkdir -p "$T"; cd "$T" || exit 1; rm -f av1.* avc.*
U=https://www.youtube.com/shorts/JuhkgUvfuYI
timeout 120 yt-dlp -q --js-runtimes node $(cookies_arg) -f 'bv*[vcodec^=av01][width<=720]' -o 'av1.%(ext)s' "$U" >/dev/null 2>&1
timeout 120 yt-dlp -q --js-runtimes node $(cookies_arg) -f 'bv*[vcodec^=avc1][width<=720]' -o 'avc.%(ext)s' "$U" >/dev/null 2>&1
A=$(ls av1.* | head -1); V=$(ls avc.* | head -1)
TIMEFORMAT='%R s wall, %U+%S s CPU'
b(){ echo "== $1"; { time ffmpeg -hide_banner -nostdin -loglevel error $2 -i "$3" -vf "fps=10,mpdecimate,scale=640:-1" -f null - 2>"$T/e.txt"; } 2>&1; head -c 160 "$T/e.txt" | tr '\n' ' '; echo; }
for r in 1 2; do
b "AV1 software (run $r)" "" "$A"
b "H.264 software (run $r)" "" "$V"
b "H.264 hardware NDK (run $r)" "-ndk_codec 1 -c:v h264_mediacodec" "$V"
b "AV1 hardware NDK (run $r)" "-ndk_codec 1 -c:v av1_mediacodec" "$A"
done
echo "== frame check H.264 hw NDK vs sw (should match):"
echo "hw $(ffmpeg -hide_banner -nostdin -loglevel error -ndk_codec 1 -c:v h264_mediacodec -i "$V" -vf fps=10 -f framemd5 - 2>/dev/null | grep -vc '^#')  sw $(ffmpeg -hide_banner -nostdin -loglevel error -i "$V" -vf fps=10 -f framemd5 - 2>/dev/null | grep -vc '^#')"
rm -f av1.* avc.*
