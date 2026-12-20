C=~/poco-scraper/runner/cookies.txt
U='https://www.youtube.com/watch?v=dQw4w9WgXcQ'
echo "ytdlp: $(yt-dlp --version 2>&1 | head -1)"
echo "=== -F: are any formats offered at all? (tail) ==="
yt-dlp -F --no-warnings --cookies "$C" "$U" 2>&1 | tail -15
echo "=== which player_client returns a usable format (simulate, no download) ==="
for CL in default tv tv_simply ios web web_safari mweb android; do
  R=$(yt-dlp --no-warnings --cookies "$C" --extractor-args "youtube:player_client=$CL" -f 'b/bv*+ba/bv*' --simulate --print "%(format_id)s %(height)sp" "$U" 2>&1)
  if echo "$R" | grep -qiE 'error|not available|sign in|429|unavailable'; then
    echo "$CL: FAIL -> $(echo "$R" | grep -iE 'Requested format|not available|sign in|429|too many|unavailable' | head -1 | cut -c1-80)"
  else
    echo "$CL: OK -> $(echo "$R" | tail -1)"
  fi
done
