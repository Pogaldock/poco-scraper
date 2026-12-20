cat > ~/setup_pot.sh <<'INNER'
exec > ~/poco-scraper/status/pot_setup.txt 2>&1
set -x
echo "START $(date -u)"
yes | pkg install -y nodejs || yes | pkg install -y nodejs-lts
node --version; npm --version
pip install -U bgutil-ytdlp-pot-provider
rm -rf ~/bgutil
git clone --depth 1 https://github.com/Brainicism/bgutil-ytdlp-pot-provider ~/bgutil
cd ~/bgutil/server && npm install --no-audit --no-fund && (npx tsc || npm run build)
echo "BUILD_DONE $(date -u)"
pkill -f 'bgutil.*main.js' 2>/dev/null
setsid node ~/bgutil/server/build/main.js >> ~/poco-scraper/logs/pot_server.log 2>&1 < /dev/null &
sleep 4
curl -s -m 8 http://127.0.0.1:4416/ping && echo " POT_UP" || echo " POT_DOWN"
echo "DONE $(date -u)"
INNER
setsid bash ~/setup_pot.sh < /dev/null > /dev/null 2>&1 &
echo "POT setup launched in background (writing to status/pot_setup.txt)"
