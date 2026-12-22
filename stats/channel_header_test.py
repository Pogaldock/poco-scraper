#!/usr/bin/env python3
"""Rate test (22 Dec 2026): read subscriber + video counts from YouTube channel pages,
no API quota. One plain page fetch per channel; the numbers are parsed from the page
header ("309K subscribers", "1.2K videos").

Usage: channel_header_test.py IDS_FILE PART NPARTS THREADS MINUTES OUT_JSONL
Writes one JSON line per channel: id, status, subs_text, videos_text, secs, note.
Stops early if YouTube starts refusing (25 refusals in a row), so a throttle never escalates.
"""
import json, re, sys, time, threading, queue, urllib.request, urllib.error

ids_file, part, nparts, threads, minutes, out = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), float(sys.argv[5]), sys.argv[6]
ids = [l.strip() for l in open(ids_file) if l.strip()][part::nparts]
q = queue.Queue(); [q.put(i) for i in ids]
deadline = time.time() + minutes * 60
lock = threading.Lock(); fails_in_row = [0]; stop = [False]
outf = open(out, "w")

NUM = r"([0-9][0-9.,]*\s?[KMB]?)"
SUBS = [re.compile(r'"(?:content|simpleText)":"' + NUM + r' subscribers?"'),
        re.compile(r'"text":"' + NUM + r'"\},\{"text":" subscribers?"')]
VIDS = [re.compile(r'"(?:content|simpleText)":"' + NUM + r' videos?"'),
        re.compile(r'"text":"' + NUM + r'"\},\{"text":" videos?"')]
HDR = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
       "Accept-Language": "en-US,en;q=0.9", "Cookie": "CONSENT=YES+1; SOCS=CAI"}

def first(pats, html):
    for p in pats:
        m = p.search(html)
        if m: return m.group(1)
    return None

def work():
    while not stop[0] and time.time() < deadline:
        try: cid = q.get_nowait()
        except queue.Empty: return
        t0 = time.time(); rec = {"id": cid}
        try:
            req = urllib.request.Request(f"https://www.youtube.com/channel/{cid}?hl=en&gl=US", headers=HDR)
            with urllib.request.urlopen(req, timeout=20) as r:
                html = r.read().decode("utf-8", "replace"); rec["status"] = r.status; final = r.geturl()
            if "google.com/sorry" in final or "consent." in final:
                rec["note"] = "redirect:" + final.split("?")[0]
            elif "This channel doesn't exist" in html or '"alerts"' in html and "isn't available" in html:
                rec["note"] = "gone"
            rec["subs_text"] = first(SUBS, html); rec["videos_text"] = first(VIDS, html)
            ok = rec.get("note") is None or rec.get("note") == "gone"
        except urllib.error.HTTPError as e:
            rec["status"] = e.code; ok = e.code == 404
        except Exception as e:
            rec["status"] = 0; rec["note"] = type(e).__name__; ok = False
        rec["secs"] = round(time.time() - t0, 2)
        with lock:
            outf.write(json.dumps(rec) + "\n"); outf.flush()
            fails_in_row[0] = 0 if ok else fails_in_row[0] + 1
            if fails_in_row[0] >= 25:
                stop[0] = True; print("STOP: 25 refusals in a row", rec, flush=True)

start = time.time()
ts = [threading.Thread(target=work) for _ in range(threads)]
[t.start() for t in ts]; [t.join() for t in ts]
outf.close()
recs = [json.loads(l) for l in open(out)]
n = len(recs); el = time.time() - start
got_s = sum(1 for r in recs if r.get("subs_text")); got_v = sum(1 for r in recs if r.get("videos_text"))
codes = {}
for r in recs: codes[str(r.get("status")) + ("/" + r["note"] if r.get("note") else "")] = codes.get(str(r.get("status")) + ("/" + r["note"] if r.get("note") else ""), 0) + 1
summary = {"part": part, "threads": threads, "fetched": n, "minutes": round(el / 60, 2), "per_hour": round(n / el * 3600),
           "with_subs": got_s, "with_videos": got_v, "statuses": codes, "stopped_early": stop[0]}
print(json.dumps(summary)); json.dump(summary, open(out + ".summary.json", "w"))
