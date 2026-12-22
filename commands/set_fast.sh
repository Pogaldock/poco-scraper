# Throughput settings (22 Dec 2026, Rowan): as fast as the phone allows, under the
# documented ~2000 videos/h for a logged-in account. config.env is local-only.
cd "$(dirname "$0")/.." || exit 1
C=runner/config.env
sed -i '/^MAX_PER_HOUR=/d;/^MAX_LANES=/d;/^MIN_GAP_SECONDS=/d' "$C"
printf 'MAX_LANES=8\nMIN_GAP_SECONDS=3\nMAX_PER_HOUR=1800\n' >> "$C"
grep -E '^(MAX_PER_HOUR|MAX_LANES|MIN_GAP_SECONDS)=' "$C"; echo "cores: $(nproc)  mem free MB: $(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)"
