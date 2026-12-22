# 22 Dec 2026: node died at 01:36Z, most likely Android's low-memory killer: 4 lanes started
# within 15 s (3 s spacing), each start checked free memory before the previous lane had used it.
# 5 lanes / 10 s spacing / 1200 MB floor: same CPU-bound throughput, no burst.
cd "$(dirname "$0")/.." || exit 1
C=runner/config.env
sed -i '/^MAX_LANES=/d;/^MIN_GAP_SECONDS=/d;/^MIN_MEM_MB=/d' "$C"
printf 'MAX_LANES=5\nMIN_GAP_SECONDS=10\nMIN_MEM_MB=1200\n' >> "$C"
grep -E '^(MAX_LANES|MIN_GAP_SECONDS|MIN_MEM_MB|MAX_PER_HOUR)=' "$C"
echo "mem free MB now: $(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)"
