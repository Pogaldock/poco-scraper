#!/data/data/com.termux/files/usr/bin/bash
# One-shot setup for the Poco node. Idempotent: safe to re-run.
# Run it in Termux with:
#   curl -fsSL https://raw.githubusercontent.com/Pogaldock/poco-scraper/main/bootstrap.sh | bash
# It installs tools, clones the repo, walks you through the 3 logins, and sets
# the runner to start on boot. Nothing secret is ever committed.

set -e
REPO_SSH_NAME="poco-scraper"
REPO="Pogaldock/poco-scraper"
DEST="$HOME/$REPO_SSH_NAME"
say(){ printf '\n\033[1;36m==> %s\033[0m\n' "$*"; }
ask(){ local p="$1" v; read -r -p "$p" v; printf '%s' "$v"; }

say "1/6  Installing packages (git, ffmpeg, imagemagick, python, rclone, openssh)"
pkg update -y >/dev/null 2>&1 || true
pkg install -y git ffmpeg imagemagick python rclone openssh termux-api >/dev/null 2>&1
pip install -q --upgrade yt-dlp

say "2/6  Getting the code"
if [ -d "$DEST/.git" ]; then git -C "$DEST" pull -q || true; else git clone -q "https://github.com/$REPO.git" "$DEST"; fi
cd "$DEST"
[ -f runner/config.env ] || cp runner/config.example.env runner/config.env

say "3/6  GitHub token (so the phone can push artifacts back)"
echo "Make a FINE-GRAINED token: github.com/settings/tokens  ->  only this repo,"
echo "Repository permissions: Contents = Read and write.  Paste it here (hidden)."
read -r -s -p "GitHub token: " GHT; echo
if [ -n "$GHT" ]; then
  sed -i "s|^GH_TOKEN=.*|GH_TOKEN=\"$GHT\"|" runner/config.env
  git remote set-url origin "https://x-access-token:${GHT}@github.com/${REPO}.git"
  echo "token stored locally (gitignored) and wired into git remote."
fi

say "4/6  Google Drive (rclone) — a browser/OAuth step"
echo "This opens rclone's config. Choose:  n (new)  ->  name it exactly: gdrive"
echo "   ->  storage: drive  ->  accept defaults  ->  y to authorize in browser."
read -r -p "Press Enter to start rclone config (or s to skip for now): " s
[ "$s" != "s" ] && rclone config || echo "skipped — you can run 'rclone config' later."

say "5/6  ntfy phone alerts (optional)"
RND="poco-$(head -c6 /dev/urandom | base64 | tr -dc 'a-z0-9' | head -c10)"
echo "Your private alert topic is: $RND"
echo "In the free ntfy app (or ntfy.sh), SUBSCRIBE to that exact topic to get pushes."
sed -i "s|^NTFY_TOPIC=.*|NTFY_TOPIC=\"$RND\"|" runner/config.env

say "6/6  Start on boot + run now"
mkdir -p "$HOME/.termux/boot"
cat > "$HOME/.termux/boot/start-poco.sh" <<EOF
#!/data/data/com.termux/files/usr/bin/bash
termux-wake-lock
cd "$DEST" && bash runner/run.sh >> "$DEST/logs/boot.log" 2>&1 &
EOF
chmod +x "$HOME/.termux/boot/start-poco.sh"
chmod +x runner/*.sh bootstrap.sh
echo
echo "Setup done. Install the Termux:Boot app once (F-Droid) so it auto-starts after reboot."
echo "Starting the runner now..."
termux-wake-lock 2>/dev/null || true
nohup bash runner/run.sh >> logs/boot.log 2>&1 &
echo "Running. Watch:  tail -f $DEST/logs/boot.log"
