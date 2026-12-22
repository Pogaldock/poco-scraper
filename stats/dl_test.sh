#!/usr/bin/env bash
# Download test (22 Dec 2026): can a GitHub runner (datacenter IP, no cookies) get
# metadata, subtitles, audio and 720p video for 100 videos? Saves the real error text.
# Stops early after 15 bot-check walls in a row (no point hammering a blocked address).
set -u
mkdir -p dl && cd dl
echo "runner IP: $(curl -s https://api.ipify.org)" | tee ip.txt
walls=0
for id in $(python3 -c "import json;print(' '.join(json.load(open('../stats/dl_test_ids.json'))))"); do
  u="https://www.youtube.com/watch?v=$id"
  for mode in meta subs audio video; do
    case $mode in
      meta)  a=(--skip-download --write-info-json) ;;
      subs)  a=(--skip-download --write-subs --write-auto-subs --sub-langs 'en,en-orig' --sub-format vtt) ;;
      audio) a=(-f 'ba' -x --audio-format m4a) ;;
      video) a=(-f 'bv*+ba/b' -S 'res:720,vcodec:h264' --merge-output-format mp4) ;;
    esac
    start=$(date +%s)
    timeout 300 yt-dlp -v --js-runtimes node --no-playlist --retries 3 --socket-timeout 30 "${a[@]}" -o "${id}.${mode}.%(ext)s" "$u" > "${id}.${mode}.log" 2>&1; rc=$?
    got=$(ls ${id}.${mode}.* 2>/dev/null | grep -v '\.log$' | tr '\n' ' ')
    err=$(grep -E "ERROR|Sign in|bot|HTTP Error|not available|429|403" "${id}.${mode}.log" | head -2 | tr '\n' ' ' | cut -c1-240)
    echo "{\"id\":\"$id\",\"mode\":\"$mode\",\"rc\":$rc,\"secs\":$(( $(date +%s)-start )),\"files\":\"$got\",\"err\":$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$err")}" | tee -a ../dl_results.jsonl
    if echo "$err" | grep -qiE "Sign in|not a bot"; then walls=$((walls+1)); else walls=0; fi
    if [ $walls -ge 15 ]; then echo "STOP: 15 bot-check walls in a row" | tee -a ../dl_results.jsonl; break 2; fi
    sleep 3
  done
done
du -sh . | tee -a ../dl_results.jsonl
