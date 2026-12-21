#!/data/data/com.termux/files/usr/bin/bash
# READ-ONLY: list every process the heartbeat counts (yt-dlp|ffmpeg|bgutil|runner/),
# with parent pid, age in seconds, and command, plus who holds the locks. Kills nothing.
echo "loop lock: $(cat $HOME/.poco-locks/loop/pid 2>/dev/null)  supervisor lock: $(cat $HOME/.poco-locks/supervisor/pid 2>/dev/null)"
now=$(cut -d' ' -f1 /proc/uptime | cut -d. -f1); hz=$(getconf CLK_TCK 2>/dev/null || echo 100)
for d in /proc/[0-9]*; do
  p=${d#/proc/}; cmd=$(tr '\0' ' ' < $d/cmdline 2>/dev/null) || continue
  echo "$cmd" | grep -qE 'yt-dlp|ffmpeg|bgutil|runner/' || continue
  ppid=$(awk '{print $4}' $d/stat 2>/dev/null); st=$(awk '{print $22}' $d/stat 2>/dev/null)
  age=$(( now - st / hz ))
  pcmd=$(tr '\0' ' ' < /proc/$ppid/cmdline 2>/dev/null | cut -c1-60)
  printf "%s ppid=%s age=%ss state=%s | %s | parent: %s\n" "$p" "$ppid" "$age" "$(awk '{print $3}' $d/stat)" "$(echo "$cmd" | cut -c1-110)" "$pcmd"
done | sort -t= -k3 -n
