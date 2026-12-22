#!/usr/bin/env python3
"""Catalogue test (22 Dec 2026), one GitHub runner, no cookies: list every video of a channel
from its Videos / Shorts / Live tabs with yt-dlp's flat-playlist mode (page-level requests,
no player check). Keeps the COMPLETE raw JSON per channel+tab (gzipped), and reports coverage
vs the channel's own video count, which fields come back, whether view counts are exact,
and speed. Concurrency adapts: starts at 2, doubles after 10 clean channels (max 16), halves
on refusals; stops after 15 refused channels in a row."""
import gzip, json, os, re, subprocess, sys, threading, time, urllib.request, collections
chans = json.load(open(sys.argv[1])); os.makedirs("raw", exist_ok=True)
TABS = ["videos", "shorts", "streams"]
BAD = re.compile(r"Sign in to confirm|not a bot|HTTP Error 429|HTTP Error 403|Too Many Requests", re.I)
try: ip = urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode()
except Exception: ip = None
lock = threading.Lock(); st = {"level": 2, "clean": 0, "bad_row": 0, "stop": False, "active": 0, "pause": 0}
out = open("catalog_results.jsonl", "w"); q = list(chans)

def tab(cid, t):
    p = subprocess.run(["yt-dlp", "--flat-playlist", "-J", "--js-runtimes", "node", "--socket-timeout", "30", "--retries", "2",
                        "--extractor-args", "youtubetab:approximate_date",
                        f"https://www.youtube.com/channel/{cid}/{t}"], capture_output=True, text=True, timeout=900)
    err = p.stderr
    try: j = json.loads(p.stdout) if p.stdout.strip() else None
    except Exception: j = None
    if j: gzip.open(f"raw/{cid}.{t}.json.gz", "wt").write(json.dumps(j))
    return j, err

def one(c):
    cid = c["id"]; rec = {"id": cid, "expected": c["videos"], "tabs": {}, "t0": time.time()}
    refused = False
    for t in TABS:
        s = time.time(); j, err = tab(cid, t)
        ents = (j or {}).get("entries") or []
        rec["tabs"][t] = {"n": len(ents), "secs": round(time.time() - s, 1),
                          "refused": bool(BAD.search(err)), "missing_tab": "does not have a" in err.lower() or "This channel does not have" in err,
                          "err": " | ".join(l[:160] for l in err.splitlines() if "ERROR" in l)[:300]}
        refused |= rec["tabs"][t]["refused"]
        if ents:
            e = ents[0]
            rec["tabs"][t]["fields"] = sorted(k for k, v in e.items() if v not in (None, "", [], {}))
            vc = [x.get("view_count") for x in ents if x.get("view_count") is not None]
            rec["tabs"][t]["views_n"] = len(vc)
            big = [v for v in vc if v >= 100000]
            rec["tabs"][t]["views_round_share"] = round(sum(1 for v in big if v % 1000 == 0) / len(big), 3) if big else None
            rec["tabs"][t]["dates_n"] = sum(1 for x in ents if x.get("upload_date") or x.get("timestamp"))
        if j and t == "videos":
            rec["channel_fields"] = sorted(k for k, v in j.items() if k != "entries" and v not in (None, "", [], {}))
    rec["listed"] = sum(v["n"] for v in rec["tabs"].values()); rec["secs"] = round(time.time() - rec["t0"], 1); rec["refused"] = refused
    return rec

def worker(c, lvl):
    try: rec = one(c)
    except Exception as e: rec = {"id": c["id"], "error": repr(e)[:200], "refused": False, "listed": 0, "expected": c["videos"]}
    rec["level"] = lvl
    with lock:
        out.write(json.dumps(rec) + "\n"); out.flush(); st["active"] -= 1
        if rec["refused"]:
            st["bad_row"] += 1; st["clean"] = 0; st["level"] = max(1, st["level"] // 2); st["pause"] = time.time() + 30
            if st["bad_row"] >= 15: st["stop"] = True
        else:
            st["bad_row"] = 0; st["clean"] += 1
            if st["clean"] >= 10 and st["level"] < 16: st["level"] *= 2; st["clean"] = 0
        print(f"{time.strftime('%H:%M:%S')} {rec['id']} lvl{lvl} listed {rec.get('listed')}/{rec.get('expected')} {rec.get('secs')}s refused={rec['refused']}", flush=True)

ths = []; start = time.time()
while q and not st["stop"]:
    with lock:
        go = time.time() >= st["pause"] and st["active"] < st["level"]
        if go: c = q.pop(0); st["active"] += 1; lvl = st["level"]
    if go: t = threading.Thread(target=worker, args=(c, lvl)); t.start(); ths.append(t)
    else: time.sleep(0.3)
for t in ths: t.join()
out.close()
R = [json.loads(l) for l in open("catalog_results.jsonl")]
ok = [r for r in R if not r.get("refused") and not r.get("error")]
cov = [min(r["listed"] / r["expected"], 2) for r in ok if r["expected"]]
fields = collections.Counter(f for r in ok for t in r.get("tabs", {}).values() for f in t.get("fields", []))
chf = collections.Counter(f for r in ok for f in r.get("channel_fields", []))
el = time.time() - start
summ = {"ip": ip, "channels": len(R), "ok": len(ok), "refused": sum(r.get("refused", False) for r in R), "errors": sum(1 for r in R if r.get("error")),
        "stopped_early": st["stop"], "minutes": round(el / 60, 1), "channels_per_hour": round(len(R) / el * 3600),
        "videos_listed": sum(r["listed"] for r in ok), "videos_per_hour": round(sum(r["listed"] for r in ok) / el * 3600),
        "coverage_median": sorted(cov)[len(cov) // 2] if cov else None,
        "coverage_ge_90pct": sum(1 for x in cov if x >= 0.9), "coverage_lt_50pct": sum(1 for x in cov if x < 0.5),
        "per_level": {l: {"channels": sum(1 for r in R if r.get("level") == l), "refused": sum(1 for r in R if r.get("level") == l and r.get("refused"))} for l in sorted({r.get("level") for r in R})},
        "video_fields": dict(fields.most_common()), "channel_fields": dict(chf.most_common()),
        "views_round_share_median": sorted([t["views_round_share"] for r in ok for t in r["tabs"].values() if t.get("views_round_share") is not None] or [None])[0],
        "first_errors": [r.get("error") or {k: v["err"] for k, v in r["tabs"].items() if v["err"]} for r in R if r.get("error") or any(v["err"] for v in r.get("tabs", {}).values())][:6]}
json.dump(summ, open("catalog_summary.json", "w"), indent=1); print(json.dumps(summ, indent=1))
