# One request: does the original Download export still log in? Uses a throwaway copy.
T="${TMPDIR:-$HOME}/tx"; mkdir -p "$T"; cp -f "$HOME/storage/shared/Download/www.youtube.com_cookies.txt" "$T/c.txt"
timeout 120 yt-dlp -v --simulate --no-playlist --cookies "$T/c.txt" "https://www.youtube.com/watch?v=jNQXAC9IVRw" > "$T/l" 2>&1
grep -E 'account cookies|player API|Sign in|ERROR|Downloading [0-9]+ format|format\(s\)' "$T/l" | cut -c1-150 | head -8
grep -q 'Sign in to confirm' "$T/l" && echo RESULT=BOTCHECK || { grep -q ERROR "$T/l" && echo RESULT=OTHER_ERROR || echo RESULT=OK; }
