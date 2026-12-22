#!/usr/bin/env python3
"""Adaptive download test (22 Dec 2026), one GitHub runner, no cookies.
Per video, four yt-dlp tries: meta (info.json + heatmap), subs, audio, 720p video.
Concurrency starts at 1 and doubles (max 16) after each 10 clean videos; any bot-check
wall / 429 / 403 halves it and pauses 30 s. Every video records the level it ran at, so the
summary gives videos/min and success rate per level. Stops if 15 videos in a row are walled.
"""
import json, os, re, subprocess, sys, threading, time, urllib.request
ids = json.load(open(sys.argv[1])); os.makedirs("dl", exist_ok=True)
MODES = {
    "meta":  ["--skip-download", "--write-info-json"],
    "subs":  ["--skip-download", "--write-subs", "--write-auto-subs", "--sub-langs", "en,en-orig", "--sub-format", "vtt"],
    "audio": ["-f", "ba", "-x", "--audio-format", "m4a"],
    "video": ["-f", "bv*+ba/b", "-S", "res:720,vcodec:h264", "--merge-output-format", "mp4"],
}
WALL = re.compile(r"Sign in to confirm|not a bot|HTTP Error 429|HTTP Error 403|Too Many Requests", re.I)
try: ip = urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode()
except Exception: ip = None
print("runner IP:", ip, flush=True)
lock = threading.Lock()
st = {"level": 1, "clean_streak": 0, "walled_streak": 0, "pause_until": 0, "stop": False, "active": 0}
out = open("dl_results.jsonl", "a"); queue = list(ids)

def one(vid, level):
    rec = {"id": vid, "level": level, "t0": time.time(), "modes": {}}
    for mode, args in MODES.items():
        t = time.time()
        p = subprocess.run(["yt-dlp", "-v", "--js-runtimes", "node", "--no-playlist", "--retries", "2", "--socket-timeout", "30",
                            *args, "-o", f"dl/{vid}.{mode}.%(ext)s", f"https://www.youtube.com/watch?v={vid}"],
                           capture_output=True, text=True, timeout=600)
        log = p.stderr + p.stdout
        files = [f for f in os.listdir("dl") if f.startswith(f"{vid}.{mode}.")]
        size = sum(os.path.getsize(f"dl/{f}") for f in files)
        errs = [l for l in log.splitlines() if "ERROR" in l or WALL.search(l)][:2]
        rec["modes"][mode] = {"ok": bool(files), "rc": p.returncode, "secs": round(time.time() - t, 1), "bytes": size,
                              "wall": bool(WALL.search(log)), "err": " | ".join(e[:200] for e in errs)}
        for f in files:   # keep the runner's disk small: record and delete media
            if mode in ("audio", "video"): os.remove(f"dl/{f}")
    rec["secs"] = round(time.time() - rec["t0"], 1)
    rec["walled"] = any(m["wall"] for m in rec["modes"].values())
    return rec

def worker(vid, level):
    try: rec = one(vid, level)
    except Exception as e: rec = {"id": vid, "level": level, "error": repr(e)[:200], "walled": False, "modes": {}}
    with lock:
        out.write(json.dumps(rec) + "\n"); out.flush(); st["active"] -= 1
        if rec["walled"]:
            st["walled_streak"] += 1; st["clean_streak"] = 0
            st["level"] = max(1, st["level"] // 2); st["pause_until"] = time.time() + 30
            if st["walled_streak"] >= 15: st["stop"] = True
        else:
            st["walled_streak"] = 0; st["clean_streak"] += 1
            if st["clean_streak"] >= 10 and st["level"] < 16:
                st["level"] *= 2; st["clean_streak"] = 0
        oks = "".join("Y" if rec["modes"].get(m, {}).get("ok") else ("W" if rec["modes"].get(m, {}).get("wall") else "n") for m in MODES)
        print(f"{time.strftime('%H:%M:%S')} {vid} lvl{level} {oks} {rec.get('secs')}s -> level {st['level']}", flush=True)

threads = []
while queue and not st["stop"]:
    with lock:
        can = time.time() >= st["pause_until"] and st["active"] < st["level"]
        if can: vid = queue.pop(0); st["active"] += 1; lvl = st["level"]
    if can:
        t = threading.Thread(target=worker, args=(vid, lvl)); t.start(); threads.append(t)
    else: time.sleep(0.5)
for t in threads: t.join()
out.close()
recs = [json.loads(l) for l in open("dl_results.jsonl")]
summary = {"ip": ip, "videos": len(recs), "stopped_early": st["stop"], "levels": {}}
for lvl in sorted({r["level"] for r in recs}):
    rs = [r for r in recs if r["level"] == lvl]; t0 = min(r.get("t0", 0) for r in rs); t1 = max(r.get("t0", 0) + r.get("secs", 0) for r in rs)
    summary["levels"][lvl] = {"videos": len(rs), "walled": sum(r["walled"] for r in rs), "per_min": round(len(rs) / max(t1 - t0, 1) * 60, 2),
                              **{m: sum(1 for r in rs if r["modes"].get(m, {}).get("ok")) for m in MODES}}
summary["first_errors"] = [{m: v["err"] for m, v in r["modes"].items() if v["err"]} for r in recs if any(v["err"] for v in r["modes"].values())][:5]
json.dump(summary, open("dl_summary.json", "w"), indent=1); print(json.dumps(summary, indent=1))
