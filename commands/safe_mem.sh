# 22 Dec 2026, Rowan chose A: Android killed Termux for LOW_MEMORY at 01:36:57Z (exit-info reason=3).
# 4 lanes started within 15 s with 3 s spacing. 5 lanes / 10 s spacing / 1200 MB floor.
cd "$(dirname "$0")/.." || exit 1
C=runner/config.env
sed -i '/^MAX_LANES=/d;/^MIN_GAP_SECONDS=/d;/^MIN_MEM_MB=/d' "$C"
printf 'MAX_LANES=5\nMIN_GAP_SECONDS=10\nMIN_MEM_MB=1200\n' >> "$C"
grep -E '^(MAX_LANES|MIN_GAP_SECONDS|MIN_MEM_MB|MAX_PER_HOUR)=' "$C"
