# 6 lanes = one per core; 8 measured no faster (CPU-bound), only hotter
cd "$(dirname "$0")/.." || exit 1
sed -i "/^MAX_LANES=/d" runner/config.env && echo MAX_LANES=6 >> runner/config.env
grep -E "^(MAX_LANES|MAX_PER_HOUR|MIN_GAP_SECONDS)=" runner/config.env
