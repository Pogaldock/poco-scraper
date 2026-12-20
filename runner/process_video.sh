#!/data/data/com.termux/files/usr/bin/bash
# Process ONE video URL end to end.
#   download -> Drive archive -> contact sheets -> audio (for transcription)
#   -> public library artifacts.  Big media stays in work/ (gitignored) and
#   is deleted after upload.  Only light, non-personal artifacts are committed.
#
# Usage: process_video.sh <url>
# Returns: 0 ok, 10 = 429/rate-limited (caller should back off), 1 = other error.

. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

URL="$1"
[ -z "$URL" ] && { log "process_video: no url"; exit 1; }

JOBDIR="$WORK/$$"; mkdir -p "$JOBDIR"; cd "$JOBDIR" || exit 1
cleanup() { cd "$ROOT"; rm -rf "$JOBDIR"; }
trap cleanup EXIT

log "download start"
# --- 1. Download (paced). Subtitles use EXACT lang codes, never 'en.*':
#        'en.*' matches every auto-translated track (en-de-DE, en-fr-FR, ...),
#        firing a request burst that trips a subtitle-only 429. Success is
#        judged by "is the video on disk", so a subtitle/metadata hiccup never
#        discards a good video or pauses the queue. ---
DL_LOG="$JOBDIR/dl.log"
yt-dlp \
      --no-playlist \
      --no-warnings \
      --retries 10 --fragment-retries 10 \
      $(cookies_arg) \
      --sleep-requests 2 --min-sleep-interval 2 --max-sleep-interval 6 \
      --write-info-json \
      --write-auto-subs --write-subs --sub-langs 'en,en-orig' --sub-format vtt \
      -f 'bv*[height<=1080]+ba/b[height<=1080]/b' \
      --merge-output-format mp4 \
      -o 'v.%(ext)s' "$URL" >"$DL_LOG" 2>&1 || true

VID_FILE="$(ls v.mp4 v.mkv v.webm 2>/dev/null | head -1)"
INFO_JSON="$(ls v.info.json 2>/dev/null | head -1)"
if [ -z "$VID_FILE" ]; then
  # No video on disk => a real failure. Only here does 429 mean "back off".
  if grep -qiE '429|too many requests|rate.?limit|sign in to confirm' "$DL_LOG"; then
    log "rate-limited (429): no video produced, backing off"
    exit 10
  fi
  log "download failed (no video, non-429); see today's log"
  sed -e 's/[A-Za-z0-9_-]\{20,\}/[REDACTED]/g' "$DL_LOG" | tail -5 >> "$LOGFILE"
  exit 1
fi
grep -qiE '429|too many requests' "$DL_LOG" && log "note: 429 on subtitles only; video kept"

# --- 2. Identify + build public meta.json (public fields only). ---
VID_ID="$(python3 - "$INFO_JSON" <<'PY'
import json,sys,re
try:
    d=json.load(open(sys.argv[1]))
except Exception:
    print(""); sys.exit()
vid=d.get("id") or ""
# Keep only non-personal, public fields:
keep={k:d.get(k) for k in
 ("id","title","uploader","uploader_id","channel","channel_id","duration",
  "view_count","like_count","comment_count","upload_date","webpage_url",
  "tags","categories","description","fps","width","height","extractor")}
print(vid)
import os
os.makedirs("meta_out",exist_ok=True)
json.dump(keep, open("meta_out/meta.json","w"), ensure_ascii=False, indent=2)
PY
)"
[ -z "$VID_ID" ] && VID_ID="vid_$(date -u +%s)"
LIBDIR="$ROOT/library/$VID_ID"; mkdir -p "$LIBDIR"
[ -f meta_out/meta.json ] && cp meta_out/meta.json "$LIBDIR/meta.json"
# Grab auto-subs if yt-dlp happened to get them (free bonus, often absent):
SUB="$(ls v*.vtt 2>/dev/null | head -1)"
[ -n "$SUB" ] && cp "$SUB" "$LIBDIR/captions.vtt"

log "building contact sheets for $VID_ID"
# --- 3. Contact sheets. Two timestamped grids, cells SHEET_THUMB_W wide:
#   (a) sheet_*  steady grid, 1 frame / SECS_PER_FRAME (default 1s) for rhythm/pacing
#   (b) cuts_*   one frame at every hard cut (scene change) so no transition is
#               missed whatever the cadence -- the real tool for editing analysis.
mkdir -p frames cuts
FONT="$PREFIX/share/fonts/TTF/DejaVuSans.ttf"; [ -f "$FONT" ] || FONT=""
DRAW="drawtext=text='%{pts\\:hms}':x=8:y=8:fontsize=24:fontcolor=white:box=1:boxcolor=black@0.6"
[ -n "$FONT" ] && DRAW="drawtext=fontfile=$FONT:text='%{pts\\:hms}':x=8:y=8:fontsize=24:fontcolor=white:box=1:boxcolor=black@0.6"
TW="${SHEET_THUMB_W:-512}"; TILE="${SHEET_TILE:-5x6}"
# (a) steady grid
ffmpeg -loglevel error -i "$VID_FILE" \
  -vf "fps=1/${SECS_PER_FRAME:-1},${DRAW},scale=${TW}:-1" \
  -q:v 3 "frames/f%05d.jpg" 2>>"$LOGFILE"
if [ "$(ls frames/*.jpg 2>/dev/null | wc -l | tr -d ' ')" -gt 0 ]; then
  montage frames/*.jpg -tile "$TILE" -geometry +3+3 -background '#111' \
    "$LIBDIR/sheet_%d.jpg" 2>>"$LOGFILE" || log "montage failed (imagemagick?)"
fi
# (b) scene-cut grid (one frame per hard cut)
ffmpeg -loglevel error -i "$VID_FILE" \
  -vf "select='gt(scene,${SCENE_THRESH:-0.3})',${DRAW},scale=${TW}:-1" \
  -fps_mode vfr -q:v 3 "cuts/c%05d.jpg" 2>>"$LOGFILE"
if [ "$(ls cuts/*.jpg 2>/dev/null | wc -l | tr -d ' ')" -gt 0 ]; then
  montage cuts/*.jpg -tile "$TILE" -geometry +3+3 -background '#111' \
    "$LIBDIR/cuts_%d.jpg" 2>>"$LOGFILE" || log "cuts montage failed"
fi

# --- 4. Audio for transcription (small), queued for the Actions worker. ---
ffmpeg -loglevel error -i "$VID_FILE" -vn -ac 1 -ar 16000 -c:a libopus -b:a 24k \
  "$LIBDIR/audio.opus" 2>>"$LOGFILE" || log "audio extract failed"

# --- 5. Archive full video to Drive (NOT to the repo). Drive path kept LOCAL. ---
ARCHIVED="no"
if command -v rclone >/dev/null 2>&1 && [ -n "${DRIVE_REMOTE:-}" ]; then
  if rclone copyto "$VID_FILE" "${DRIVE_REMOTE}:${DRIVE_PATH}/${VID_ID}.mp4" \
        --low-level-retries 10 2>>"$LOGFILE"; then
    ARCHIVED="yes"
    # Local-only mapping id -> drive path (gitignored, never public):
    python3 - "$ROOT/runner/drive_index.local.json" "$VID_ID" "${DRIVE_PATH}/${VID_ID}.mp4" <<'PY'
import json,sys,os
p,vid,path=sys.argv[1],sys.argv[2],sys.argv[3]
d=json.load(open(p)) if os.path.exists(p) else {}
d[vid]=path; json.dump(d,open(p,"w"),indent=2)
PY
  else
    log "Drive upload failed for $VID_ID (kept local)"
  fi
fi

# Public marker: archived yes/no, no link.
python3 - "$LIBDIR/meta.json" "$ARCHIVED" <<'PY'
import json,sys
p,arch=sys.argv[1],sys.argv[2]
try: d=json.load(open(p))
except Exception: d={}
d["archived_to_drive"]= (arch=="yes")
d["transcript_status"]="pending"   # Actions worker flips this to "done"
json.dump(d,open(p,"w"),ensure_ascii=False,indent=2)
PY

# --- 6. Free phone disk unless told to keep ---
if [ "${KEEP_VIDEO_LOCAL_AFTER_UPLOAD:-0}" = "0" ] && [ "$ARCHIVED" = "yes" ]; then
  rm -f "$VID_FILE"
fi

log "done $VID_ID (sheets=$([ -f "$LIBDIR/sheet_0.jpg" ] && echo yes || echo no), audio=$([ -f "$LIBDIR/audio.opus" ] && echo yes || echo no), drive=$ARCHIVED)"
exit 0
