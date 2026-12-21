D="$HOME/storage/shared/SymbiozeScrape"
n=$(ls "$D" 2>/dev/null | grep -iE '\.(mp4|mkv|webm|mov|m4v)$' | wc -l | tr -d ' ')
totk=$(du -sk "$D" 2>/dev/null | cut -f1)
echo "master_count=$n"
echo "master_total_kb=$totk"
[ "${n:-0}" -gt 0 ] && echo "master_avg_kb=$(( totk / n ))"
echo "-- library (repo) --"
echo "lib_dirs=$(ls -1d "$ROOT"/library/*/ 2>/dev/null | wc -l | tr -d ' ')"
echo "-- free space --"
df -k "$HOME/storage/shared" 2>/dev/null | tail -1
echo "-- biggest 3 masters (kb) --"
du -k "$D"/* 2>/dev/null | sort -rn | head -3
