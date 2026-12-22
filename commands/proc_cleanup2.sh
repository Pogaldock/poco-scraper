#!/data/data/com.termux/files/usr/bin/bash
# One-off cleanup of the leaked job copies: ONLY process_video.sh whose parent is 1
# (orphaned; the live job's parent is the runner loop), plus any stuck
# termux-media-scan helpers. Never touches run.sh, the live job, or bgutil.
n=0
for d in /proc/[0-9]*; do
  p=${d#/proc/}; cmd=$(tr '\0' ' ' < $d/cmdline 2>/dev/null) || continue
  ppid=$(awk '{print $4}' $d/stat 2>/dev/null)
  if [ "$ppid" = "1" ] && echo "$cmd" | grep -q "runner/process_video.sh"; then
    pkill -9 -P "$p" 2>/dev/null; kill -9 "$p" 2>/dev/null && n=$((n+1))
  fi
done
echo "orphaned process_video.sh killed: $n"
echo "stuck media-scan helpers killed: $(pgrep -f termux-media-scan | wc -l)"; pkill -9 -f termux-media-scan 2>/dev/null
echo "counted processes now: $(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' | wc -l)"
