# Decode benchmark on the phone, same Short: AV1 software vs H.264 software vs H.264 hardware (MediaCodec).
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
T="${TMPDIR:-$HOME}/bench"; mkdir -p "$T"; cd "$T" || exit 1; rm -f av1.* avc.*
U=https://www.youtube.com/shorts/JuhkgUvfuYI
echo "mediacodec decoders: $(ffmpeg -hide_banner -decoders 2>/dev/null | grep -o '[a-z0-9]*_mediacodec' | tr '\n' ' ')"
timeout 120 yt-dlp -q --js-runtimes node $(cookies_arg) -f 'bv*[vcodec^=av01][height<=1280][width<=720]' -o 'av1.%(ext)s' "$U" 2>&1 | tail -1
timeout 120 yt-dlp -q --js-runtimes node $(cookies_arg) -f 'bv*[vcodec^=avc1][height<=1280][width<=720]' -o 'avc.%(ext)s' "$U" 2>&1 | tail -1
ls -la av1.* avc.* 2>/dev/null | awk '{print $5, $NF}'
run(){ local s=$(date +%s.%N); timeout 300 ffmpeg -hide_banner -nostdin -loglevel error $1 -i "$2" -vf "fps=10,mpdecimate,scale=640:-1" -f null - 2>"$T/e.txt"; local rc=$?; printf '%-28s rc=%s  %.1f s  %s\n' "$3" "$rc" "$(echo "$(date +%s.%N) - $s" | bc)" "$(head -c 120 "$T/e.txt" | tr '\n' ' ')"; }
A=$(ls av1.* 2>/dev/null | head -1); V=$(ls avc.* 2>/dev/null | head -1)
[ -n "$A" ] && run "" "$A" "AV1 software"
[ -n "$V" ] && run "" "$V" "H.264 software"
[ -n "$V" ] && run "-c:v h264_mediacodec" "$V" "H.264 hardware (MediaCodec)"
[ -n "$A" ] && run "-c:v av1_mediacodec" "$A" "AV1 hardware (MediaCodec)"
[ -n "$V" ] && echo "frames H.264 hw: $(ffmpeg -hide_banner -nostdin -loglevel error -c:v h264_mediacodec -i "$V" -f framemd5 - 2>/dev/null | grep -vc '^#')  sw: $(ffmpeg -hide_banner -nostdin -loglevel error -i "$V" -f framemd5 - 2>/dev/null | grep -vc '^#')"
rm -f av1.* avc.*
