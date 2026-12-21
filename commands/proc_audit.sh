echo "matched_total=$(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' 2>/dev/null | wc -l | tr -d ' ')"
echo "-- counts by type --"
for pat in yt-dlp ffmpeg bgutil python 'process_video.sh' 'run.sh' 'sh -c'; do
  echo "$pat=$(pgrep -fc "$pat" 2>/dev/null)"
done
echo "-- process states of matched (R/S/Z/D/T) --"
for p in $(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' 2>/dev/null); do awk '{print $3}' /proc/$p/stat 2>/dev/null; done | sort | uniq -c
echo "-- defunct/zombie total on device --"
ps -A -o stat 2>/dev/null | grep -c Z 2>/dev/null || echo "ps -o unavailable"
echo "-- oldest 8 matched (etimes pid cmd) --"
for p in $(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' 2>/dev/null); do
  es=$(awk -v u=$(awk '{print $22}' /proc/$p/stat 2>/dev/null) 'BEGIN{}' 2>/dev/null); c=$(tr '\0' ' ' </proc/$p/cmdline 2>/dev/null | cut -c1-60)
  echo "$p | $c"
done | head -8
