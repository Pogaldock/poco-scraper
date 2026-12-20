# Boot auto-start + crash auto-restart watchdog
mkdir -p ~/.termux/boot
cat > ~/.termux/boot/start-poco.sh <<'B'
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
cd ~/poco-scraper
while true; do
  bash runner/run.sh >> logs/boot.log 2>&1
  echo "[watchdog] run.sh exited $(date -u); restarting in 5s" >> logs/boot.log
  sleep 5
done
B
chmod +x ~/.termux/boot/start-poco.sh
# gentler pacing + shorter cooldown
sed -i 's/^BACKOFF_SECONDS=.*/BACKOFF_SECONDS=600/' ~/poco-scraper/runner/config.env 2>/dev/null
sed -i 's/^DOWNLOAD_GAP_SECONDS=.*/DOWNLOAD_GAP_SECONDS=120/' ~/poco-scraper/runner/config.env 2>/dev/null
echo "=== boot script installed ==="; cat ~/.termux/boot/start-poco.sh
echo "=== pacing ==="; grep -E 'BACKOFF|DOWNLOAD_GAP' ~/poco-scraper/runner/config.env
echo "=== POT server ==="; curl -s -m5 http://127.0.0.1:4416/ping || echo down
