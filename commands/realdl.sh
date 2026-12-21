C=~/poco-scraper/runner/cookies.txt
U='https://www.youtube.com/watch?v=fvl5DhXNUOM'
echo "=== REAL download attempt (verbose), short clip ==="
yt-dlp -v --no-playlist --no-warnings --cookies "$C" --socket-timeout 30 \
  -f 'bv*[height<=720]+ba/b[height<=720]/b' --merge-output-format mp4 \
  -o '/tmp/rp.%(ext)s' "$U" 2>&1 | \
  grep -iE 'player API|Requested format|only images|sign in to confirm|not a bot|HTTP Error [0-9]+|403|429|too many|forbidden|forcing sabr|videoplayback|fragment|\[download\] Destination|100% of|Downloading [0-9]+ format' | tail -28
ls -la /tmp/rp.* 2>/dev/null && echo "REALDL_OK" || echo "REALDL_NO_FILE"
rm -f /tmp/rp.* 2>/dev/null
