before=$(pgrep -fc 'process_video.sh' 2>/dev/null || echo 0)
pkill -9 -f 'runner/process_video.sh' 2>/dev/null
sleep 2
after=$(pgrep -fc 'process_video.sh' 2>/dev/null || echo 0)
echo "process_video: before=$before after=$after"
echo "matched_total_now=$(pgrep -f 'yt-dlp|ffmpeg|bgutil|runner/' 2>/dev/null | wc -l | tr -d ' ')"
