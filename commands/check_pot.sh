echo "server proc:"; pgrep -f 'main.js' || echo none
echo "ping:"; curl -s -m 8 http://127.0.0.1:4416/ping || echo "no-response"
echo "--- pot_server.log tail ---"; tail -15 ~/poco-scraper/logs/pot_server.log 2>/dev/null
if ! pgrep -f 'bgutil.*main.js' >/dev/null 2>&1; then
  echo "--- direct start attempt (6s) ---"
  cd ~/bgutil/server 2>/dev/null
  ls build/ 2>/dev/null | head
  timeout 6 node build/main.js 2>&1 | head -20
fi
