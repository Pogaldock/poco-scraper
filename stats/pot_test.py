#!/usr/bin/env python3
"""PO token / client test (22 Dec 2026): does a GitHub runner (datacenter IP, no cookies) get past
YouTube's player check with a PO token provider (bgutil) or with clients that need no token?
Per variant, 10 videos: info call (the gate); if it passes, a small audio download.
A variant stops after 5 walls in a row."""
import json, os, re, subprocess, time, urllib.request
ids = json.load(open("stats/dl_test_ids.json"))[:10]
VARIANTS = {
    "default+pot":      [],
    "mweb+pot":         ["--extractor-args", "youtube:player_client=mweb"],
    "tv":               ["--extractor-args", "youtube:player_client=tv"],
    "android_vr":       ["--extractor-args", "youtube:player_client=android_vr"],
    "web_embedded":     ["--extractor-args", "youtube:player_client=web_embedded"],
    "tv_simply":        ["--extractor-args", "youtube:player_client=tv_simply"],
}
WALL = re.compile(r"Sign in to confirm|not a bot|LOGIN_REQUIRED|HTTP Error 429|HTTP Error 403", re.I)
try: ip = urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode()
except Exception: ip = None
os.makedirs("pt", exist_ok=True); res = {"ip": ip, "variants": {}}
def run(args, out):
    p = subprocess.run(["yt-dlp", "-v", "--js-runtimes", "node", "--no-playlist", "--retries", "1", "--socket-timeout", "30", *args, "-o", out],
                       capture_output=True, text=True, timeout=300)
    return p.returncode, p.stderr + p.stdout
first_log = True
for name, extra in VARIANTS.items():
    v = {"meta_ok": 0, "audio_ok": 0, "walls": 0, "tried": 0, "errors": [], "pot_seen": False}; streak = 0
    for vid in ids:
        v["tried"] += 1
        rc, log = run([*extra, "--skip-download", "--write-info-json", f"https://www.youtube.com/watch?v={vid}"], f"pt/{name}.{vid}.%(ext)s")
        if first_log:
            open("pt/first_verbose.log", "w").write(log); first_log = False
        v["pot_seen"] |= bool(re.search(r"PO Token Providers.*bgutil", log))
        ok = os.path.exists(f"pt/{name}.{vid}.info.json")
        if ok:
            v["meta_ok"] += 1; streak = 0
            rc2, log2 = run([*extra, "-f", "ba[filesize<20M]/ba", f"https://www.youtube.com/watch?v={vid}"], f"pt/{name}.{vid}.audio.%(ext)s")
            got = [f for f in os.listdir("pt") if f.startswith(f"{name}.{vid}.audio.") and not f.endswith(".part")]
            if got: v["audio_ok"] += 1; [os.remove(f"pt/{f}") for f in got]
            elif len(v["errors"]) < 3: v["errors"].append("audio: " + " | ".join(l[:180] for l in log2.splitlines() if "ERROR" in l or WALL.search(l))[:400])
        else:
            if WALL.search(log): v["walls"] += 1; streak += 1
            if len(v["errors"]) < 3: v["errors"].append("meta: " + " | ".join(l[:180] for l in log.splitlines() if "ERROR" in l or WALL.search(l))[:400])
        print(name, vid, "meta", ok, flush=True)
        if streak >= 5: v["stopped"] = "5 walls in a row"; break
        time.sleep(2)
    res["variants"][name] = v
json.dump(res, open("pot_summary.json", "w"), indent=1); print(json.dumps(res, indent=1))
