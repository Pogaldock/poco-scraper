CFG="$HOME/poco-scraper/runner/config.env"
if grep -q '^HEALTHCHECK_URL=' "$CFG" 2>/dev/null; then
  echo "status=already-present"
else
  printf '%s\n' 'HEALTHCHECK_URL="https://hc-ping.com/96fa408c-06d0-4a8b-b80f-b80b28f1f114"' >> "$CFG" && echo "status=added"
fi
echo "present_now=$(grep -c '^HEALTHCHECK_URL=' "$CFG" 2>/dev/null)"
