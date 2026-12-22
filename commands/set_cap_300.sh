# Set the hourly start cap to 300 (config.env is local-only, never in the repo).
cd "$(dirname "$0")/.." || exit 1
C=runner/config.env
sed -i '/^MAX_PER_HOUR=/d' "$C" && echo 'MAX_PER_HOUR=300' >> "$C"
grep -E '^(MAX_PER_HOUR|MAX_LANES|MIN_GAP_SECONDS)=' "$C"
