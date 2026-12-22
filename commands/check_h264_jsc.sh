# 1) Are new downloads H.264 720p and succeeding?  2) Does yt-dlp reuse the solved JS challenge between runs?
cd "$(dirname "$0")/.." || exit 1; . runner/lib.sh 2>/dev/null
echo "== newest masters (codec, size)"
for f in $(ls -1t "$HOME/storage/shared/SymbiozeScrape"/*.mp4 2>/dev/null | head -5); do
  echo "$(date -r "$f" +%H:%M) $(ffprobe -v error -select_streams v:0 -show_entries stream=codec_name,width,height -of csv=p=0 "$f") $(basename "$f")"; done
echo "== since reload (01:26Z): done=$(awk '$1>"[01:26:05]" && /\] done /' "$LOGFILE" | wc -l)  failed=$(awk '$1>"[01:26:05]" && /no-video|miss|rejected/' "$LOGFILE" | wc -l)"
T="${TMPDIR:-$HOME}/jsc"; mkdir -p "$T"
U=https://www.youtube.com/watch?v=jNQXAC9IVRw
TIMEFORMAT='%R s wall, %U+%S s CPU'
for r in 1 2; do
  echo "== verbose run $r"
  { time timeout 120 yt-dlp -v --simulate --js-runtimes node $(cookies_arg) "$U" > "$T/v$r.log" 2>&1; } 2>&1
  grep -iE 'jsc|challenge|ejs|cache|player [0-9a-f]|n sig|nsig' "$T/v$r.log" | cut -c1-150 | head -12
done
echo "== yt-dlp cache dir: $(yt-dlp --print-traffic --version >/dev/null 2>&1; ls -d "$HOME/.cache/yt-dlp"/* 2>/dev/null | tr '\n' ' ')"
