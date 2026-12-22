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

JOBDIR="$WORK/$$"; rm -rf "$JOBDIR"; mkdir -p "$JOBDIR"; cd "$JOBDIR" || exit 1
cleanup() { cd "$ROOT"; rm -rf "$JOBDIR"; }
trap cleanup EXIT

log "download start"
# --- 1. Download (paced). Subtitles are inline but NON-FATAL via --ignore-errors:
#        yt-dlp writes subs before the video, and without this a subtitle 429 would
#        abort the whole job before the video downloads (the recurring bug). With
#        --ignore-errors a subtitle miss is just a warning -> grab subs if they
#        come, skip them if they don't, and the video ALWAYS downloads.
#        Success = "is the video on disk". ---
DL_LOG="$JOBDIR/dl.log"
# Hard wall-clock cap: a stuck download can NEVER hang the loop (it is killed and
# the job retried). --socket-timeout only covers an idle socket, not a slow-drip
# stall, so the outer `timeout` is the real guard.
T_DL0=$(date +%s)
timeout -k 30 "${DL_TIMEOUT:-1200}" yt-dlp \
      --no-playlist --js-runtimes node \
      --retries 10 --fragment-retries 10 --extractor-retries 3 --socket-timeout 30 \
      $(cookies_arg) \
      --sleep-requests 2 --min-sleep-interval 2 --max-sleep-interval 6 \
      --ignore-errors \
      --write-info-json \
      --write-auto-subs --write-subs --sub-langs 'en,en-orig' --sub-format vtt \
      -f 'bv*[height<=1080]+ba/b[height<=1080]/bv*+ba/b' \
      --merge-output-format mp4 \
      -o 'v.%(ext)s' "$URL" >"$DL_LOG" 2>&1
DLRC=$?
T_DL=$(( $(date +%s) - T_DL0 ))   # download wall time (network-bound; varies with Wi-Fi)
#   No player_client override: keep yt-dlp's default cookie-compatible client set
#   (proven to return formats); never hardcode one. fetch_pot stays 'auto' to keep
#   per-video requests minimal — every extra request feeds the per-IP rate limit.
#   If formats get withheld, the exit-11 soft-retry + a fresh yt-dlp usually clear it.

VID_FILE="$(ls v.mp4 v.mkv v.webm v.mov v.m4v 2>/dev/null | head -1)"
INFO_JSON="$(ls v.info.json 2>/dev/null | head -1)"
if [ -z "$VID_FILE" ]; then
  # ONE SOURCE OF TRUTH: always preserve the real failing output (sanitized) to a
  # committed file, so diagnosis reads the ACTUAL pipeline error -- never a
  # throwaway side-probe (which keep breaking, e.g. /tmp does not exist on Termux).
  { echo "# $URL @ $(date -u +%FT%TZ)  [$(yt-dlp --version 2>/dev/null)]";
    sed -e 's/[A-Za-z0-9_-]\{24,\}/[REDACTED]/g' "$DL_LOG" | tail -45; } \
    > "${POCO_PUB:-$ROOT/status}/last_error.txt" 2>/dev/null
  # A wall-clock timeout kill (exit 124) is transient -> keep the job and retry.
  if [ "${DLRC:-0}" -eq 124 ]; then
    log "download timed out (>${DL_TIMEOUT:-1200}s); keeping job queued to retry"
    exit 11
  fi
  # Login cookies rejected by YouTube: not this video, not the IP. Exit 12 so the
  # loop stops downloading until a fresh export lands (no requests burned).
  if grep -qi 'cookies are no longer valid' "$DL_LOG"; then
    log "login cookies rejected by YouTube (rotated/revoked); need a fresh export"
    exit 12
  fi
  # No video on disk => a real failure. Only here does 429 mean "back off".
  if grep -qiE '429|too many requests|rate.?limit|sign in to confirm' "$DL_LOG"; then
    log "rate-limited (429): no video produced, backing off (see status/last_error.txt)"
    exit 10
  fi
  if grep -qiE 'requested format is not available|only images are available|no video formats|forcing sabr|nsig' "$DL_LOG"; then
    # Extraction miss (client rotation / SABR / nsig) — usually transient. Keep
    # the job queued and retry; a yt-dlp self-update often clears it.
    log "extraction miss (format/SABR/nsig): keeping job queued to retry"
    exit 11
  fi
  log "download failed (no video, non-429); see today's log"
  sed -e 's/[A-Za-z0-9_-]\{20,\}/[REDACTED]/g' "$DL_LOG" | tail -5 >> "$LOGFILE"
  exit 1
fi
grep -qiE '429|too many requests' "$DL_LOG" && log "note: 429 on subtitles only; video kept"
VID_BYTES=$(stat -c%s "$VID_FILE" 2>/dev/null || echo 0)   # for Wi-Fi-aware throughput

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
# Lane mode (POCO_PUB set): results are built in the lane's own scratch dir and the
# coordinator moves them into library/ when the lane ends (git never sees a half-write).
LIBDIR="${POCO_PUB:+$POCO_PUB/library}"; LIBDIR="${LIBDIR:-$ROOT/library}/$VID_ID"; mkdir -p "$LIBDIR"
[ -f meta_out/meta.json ] && cp meta_out/meta.json "$LIBDIR/meta.json"
# Keep the inline captions if yt-dlp grabbed them (bonus; whisper is the real
# transcript). A subtitle miss was already downgraded to a warning by --ignore-errors.
SUB="$(ls v*.vtt 2>/dev/null | head -1)"
[ -n "$SUB" ] && cp "$SUB" "$LIBDIR/captions.vtt"

# Refresh the heartbeat before the render so the supervisor's watchdog sees the
# download and the render as separate (shorter) windows, never one long stall.
heartbeat "rendering" "$VID_ID"
log "building frames for $VID_ID"
# --- 3. Frames, both timestamped:
#   (a) dense pack: fps DENSE_FPS with mpdecimate (drops near-identical frames so
#       a static shot is not 100 copies) -> individual JPGs at PACK_W wide.
#   (b) cuts: one frame per hard cut (scene change).
#   The dense pack is zipped and pushed to a GitHub Release (OFF the git tree, so
#   the repo stays small and clones stay fast). The repo keeps only a small cuts
#   montage as a browsable index. The source video is kept on the phone as the
#   master, so any density can be re-rendered later without re-downloading.
FONT="$PREFIX/share/fonts/TTF/DejaVuSans.ttf"; [ -f "$FONT" ] || FONT=""
DRAW="drawtext=text='%{pts\\:hms}':x=6:y=6:fontsize=22:fontcolor=white:box=1:boxcolor=black@0.6"
[ -n "$FONT" ] && DRAW="drawtext=fontfile=$FONT:text='%{pts\\:hms}':x=6:y=6:fontsize=22:fontcolor=white:box=1:boxcolor=black@0.6"
PACK_W="${PACK_THUMB_W:-640}"; INDEX_W="${INDEX_THUMB_W:-320}"; TILE="${SHEET_TILE:-5x6}"

# Keep the source video on the phone as the master. If Termux shared storage is
# set up (termux-setup-storage), store masters in a Gallery/Files-visible folder
# so they can be eyeballed from the phone's normal apps; otherwise fall back to
# the repo-local videos/ dir. Either location is outside git, so masters never
# leave the phone. Re-render later reads from whichever KEEPDIR exists.
if [ -d "$HOME/storage/shared" ]; then KEEPDIR="$HOME/storage/shared/SymbiozeScrape"; else KEEPDIR="$ROOT/videos"; fi
mkdir -p "$KEEPDIR"
MASTER="$KEEPDIR/${VID_ID}.${VID_FILE##*.}"
timeout -k 15 "${CP_TIMEOUT:-180}" cp -f "$VID_FILE" "$MASTER" 2>>"$LOGFILE" \
  || log "master copy to shared storage slow/failed for $VID_ID (kept in videos/ fallback path)"
# Make the phone's Gallery index it right away (needs termux-api; harmless if absent).
# LEAK FIX (22 Dec 2026): `a && b &` made bash fork a full copy of this script to run
# the scan, and termux-media-scan never returned, so every job left one sleeping
# process_video.sh behind (91 found). Braces + a simple backgrounded command means
# the child execs `timeout` directly (no bash copy), and timeout ends it in 20 s.
command -v termux-media-scan >/dev/null 2>&1 && { timeout -k 5 20 termux-media-scan "$MASTER" </dev/null >/dev/null 2>&1 & }

# Duration-aware fps so long videos do not make huge zips.
DUR=$(timeout 60 ffprobe -v error -show_entries format=duration -of csv=p=0 "$VID_FILE" 2>/dev/null | cut -d. -f1)
FPS="${DENSE_FPS:-10}"; [ "${DUR:-0}" -gt "${DENSE_LONG_SECS:-180}" ] && FPS="${DENSE_FPS_LONG:-4}"

PACK="$JOBDIR/pack"; mkdir -p "$PACK/frames" "$PACK/cuts"
# Cuts set REMOVED (22 Dec 2026, Rowan): on shaky FPV footage nearly every frame
# counted as a scene cut (2,944 cut images for a 2-min clip, more than the dense
# frames), which was most of the render time. Dense frames are unchanged and
# already hold every visual moment. Cuts can be re-derived later from the masters.
# ONE decode, two outputs (dense frames + audio). This replaces three separate full video decodes
# (dense frames, cut frames, audio) with a single read of the file, which is the
# real throughput win: decoding on the old Poco CPU was the bottleneck, not the
# download rate. The decoded video is split into a dense branch and a cuts branch,
# and the audio is pulled from the same pass. Density is UNCHANGED (same fps,
# mpdecimate, scale). mpdecimate BEFORE drawtext, else the changing timestamp makes
# every frame look unique and nothing dedupes. -map 0:a:0? makes audio optional so
# a silent video still produces frames instead of failing the whole command.
T_R0=$(date +%s)
timeout -k 30 "${RENDER_TIMEOUT:-600}" ffmpeg -nostdin -y -loglevel error -i "$VID_FILE" \
  -filter_complex "[0:v]fps=${FPS},mpdecimate,${DRAW},scale=${PACK_W}:-1[d]" \
  -map "[d]" -fps_mode vfr -q:v 3 "$PACK/frames/f%05d.jpg" \
  -map 0:a:0? -ac 1 -ar 16000 -c:a libopus -b:a 24k "$LIBDIR/audio.opus" \
  2>>"$LOGFILE" || log "single-decode ffmpeg pass failed/timed out for $VID_ID"
T_RENDER=$(( $(date +%s) - T_R0 ))   # render wall time (CPU-bound; Wi-Fi-independent)
NF=$(ls "$PACK/frames"/*.jpg 2>/dev/null | wc -l | tr -d ' ')
NC=$(ls "$PACK/cuts"/*.jpg 2>/dev/null | wc -l | tr -d ' ')

# NOTE: the in-repo cuts_*.jpg montage was removed (H2). It duplicated the cut
# frames that already ship in the Release pack (pack/cuts/*.jpg) and was the main
# driver of git-tree growth on the phone. Readers get cut frames from frames_url.

# Zip the dense pack (Termux has no 'zip'; use python stdlib) and push to Release.
FRAMES_URL=""; FRAMES_ASSET="${VID_ID}.zip"
if [ "${NF:-0}" -gt 0 ] || [ "${NC:-0}" -gt 0 ]; then
  timeout 120 python3 - "$JOBDIR" <<'PZ'
import shutil,sys,os
j=sys.argv[1]; shutil.make_archive(os.path.join(j,"pack"),"zip",root_dir=j,base_dir="pack")
PZ
  FRAMES_URL="$(upload_release_asset "$JOBDIR/pack.zip" "$FRAMES_ASSET")" || FRAMES_URL=""
  if [ -z "$FRAMES_URL" ]; then
    # Upload failed: keep the zip on the phone so a later retry re-uploads it
    # WITHOUT re-rendering. Nothing is ever lost.
    mkdir -p "$ROOT/packs_pending"; cp -f "$JOBDIR/pack.zip" "$ROOT/packs_pending/$FRAMES_ASSET" 2>>"$LOGFILE"
    log "frames: release upload failed for $VID_ID; pack kept in packs_pending/"
  fi
fi

# --- 4. Audio for transcription: already produced by the single-decode pass above
#        (same libopus 16k mono settings), picked up by the Actions worker. ---
[ -f "$LIBDIR/audio.opus" ] || log "audio missing after single-decode for $VID_ID"

# --- 5. Record what we produced in the public meta (no personal data). ---
python3 - "$LIBDIR/meta.json" "$FPS" "$NF" "$NC" "$FRAMES_ASSET" "$FRAMES_URL" "$INFO_JSON" "${T_DL:-0}" "${T_RENDER:-0}" "${VID_BYTES:-0}" <<'PM'
import json,sys
p,fps,nf,nc,asset,url,info,t_dl,t_render,vbytes=sys.argv[1:11]
try: d=json.load(open(p))
except Exception: d={}
d["frames_fps"]=int(fps); d["n_frames"]=int(nf); d["n_cuts"]=int(nc)
d["frames_asset"]=asset
d["frames_url"]=url          # public Release download url ("" if upload failed)
d["video_kept_on_phone"]=True
d["transcript_status"]="pending"
# stage timings on the phone: download is network-bound (varies with Wi-Fi),
# render is CPU-bound (the fixed bottleneck). dl_mbps is a floor: download wall
# time includes yt-dlp's polite inter-request sleeps, so true link speed is >=.
t_dl=int(t_dl); t_render=int(t_render); vbytes=int(vbytes)
tim={"download_s":t_dl,"render_s":t_render,"video_bytes":vbytes}
if t_dl>0 and vbytes>0: tim["dl_mbps"]=round(vbytes*8/1e6/t_dl,2)
d["timings"]=tim
# perishable public signals for hook/structure analysis (not in the video file)
try:
    ij=json.load(open(info))
    d["most_replayed"]=ij.get("heatmap")
    d["has_heatmap"]=bool(ij.get("heatmap"))
    d["chapters"]=ij.get("chapters")
    d["channel_follower_count"]=ij.get("channel_follower_count")
except Exception: pass
json.dump(d,open(p,"w"),ensure_ascii=False,indent=2)
PM

log "done $VID_ID (frames=$NF fps=$FPS, cuts=$NC, release=$([ -n "$FRAMES_URL" ] && echo yes || echo no), audio=$([ -f "$LIBDIR/audio.opus" ] && echo yes || echo no))"
exit 0
