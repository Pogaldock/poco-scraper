#!/usr/bin/env python3
"""Channel stats run (22 Dec 2026): subscriber + video counts for every discovered
channel, read from each channel's own page header, no API quota.

One runner = one part (crc-free: line index % NPARTS == PART). Every SAVE_SEC the runner
saves its results + a progress.json to branch stats-out-p<PART+1> (force-pushed snapshot),
so a crash loses at most SAVE_SEC of work, and a restart resumes: it loads that branch
and skips every channel already done.

Never hangs: each fetch times out after 20 s, the whole run stops at the deadline, and the
run stops cleanly after STOP_AFTER refusals in a row (YouTube pushing back); it saves first.
Channels not reached stay listed (todo count in progress.json) for the API to finish.

Usage: channel_stats_run.py IDS_FILE PART NPARTS THREADS MINUTES
Env: GH_TOKEN, REPO (owner/name) for the saves.
"""
import gzip, json, os, re, subprocess, sys, threading, queue, time, urllib.request, urllib.error

ids_file, PART, NPARTS, THREADS, MINUTES = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), float(sys.argv[5])
SAVE_SEC, STOP_AFTER = 120, 25
BRANCH = f"stats-out-p{PART + 1}"
REPO, TOKEN = os.environ["REPO"], os.environ["GH_TOKEN"]
OUT = "out.jsonl"

MULT = {"thousand": 1e3, "million": 1e6, "billion": 1e9, "K": 1e3, "M": 1e6, "B": 1e9}
LABEL = re.compile(r'"accessibilityLabel":\s*"([^"]*\b(?:subscribers?|videos?)\b[^"]*)"')
SUB_RE = re.compile(r"([0-9][0-9.,]*)\s*(thousand|million|billion|K|M|B)?\s+subscribers?")
VID_RE = re.compile(r"([0-9][0-9.,]*)\s*(thousand|million|billion|K|M|B)?\s+videos?")
INIT = re.compile(r"var ytInitialData = (\{.*?\});</script>", re.S)
HDR = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
       "Accept-Language": "en-US,en;q=0.9", "Cookie": "CONSENT=YES+1; SOCS=CAI"}

def to_num(m):
    if not m: return None
    return int(round(float(m.group(1).replace(",", "")) * MULT.get(m.group(2) or "", 1)))

def header_counts(html):
    """Counts from THIS channel's own header label, e.g. "21.8 thousand subscribers, 47 videos"."""
    m = INIT.search(html)
    if not m: return None, None, "no_initial_data"
    try: hdr = json.dumps(json.loads(m.group(1)).get("header", {}))
    except Exception: return None, None, "bad_json"
    for lab in LABEL.findall(hdr):
        s, v = to_num(SUB_RE.search(lab)), to_num(VID_RE.search(lab))
        if s is not None or v is not None: return s, v, None
    return None, None, "no_label"

def git(*a, cwd=None):
    return subprocess.run(["git", *a], cwd=cwd, capture_output=True, text=True, timeout=120)

# ---- resume from the last save of this part, if any
done = set()
url = os.environ.get("SAVE_URL") or f"https://x-access-token:{TOKEN}@github.com/{REPO}.git"
if git("clone", "-q", "--depth=1", "-b", BRANCH, url, "prev").returncode == 0 and os.path.exists("prev/out.jsonl.gz"):
    redo = 0
    with gzip.open("prev/out.jsonl.gz", "rt") as f, open(OUT, "w") as o:
        for line in f:
            r = json.loads(line)
            # Redo (22 Dec audit): rows saved before the K/M/B fix with subscribers but no video
            # count, and pages that came back without channel data (a glitch; a retry loads them).
            # A row from the fixed parser carries "v": 2 and is never redone.
            if r.get("v") != 2 and ((r.get("subs") is not None and r.get("videos") is None and not r.get("note"))
                                    or r.get("note") in ("no_initial_data", "bad_json")):
                redo += 1; continue
            o.write(line); done.add(r["id"])
    print(f"resumed: {len(done)} channels kept, {redo} to read again", flush=True)
prev_prog = {}
try: prev_prog = json.load(open("prev/progress.json"))
except Exception: pass

# This runner's public IP (GitHub hands each job a different machine/address), so a throttled
# runner can be matched to its address range afterwards.
RUNNER_IP = None
try: RUNNER_IP = urllib.request.urlopen("https://api.ipify.org", timeout=10).read().decode().strip()
except Exception: pass
print("runner IP:", RUNNER_IP, flush=True)

ids = [l.strip() for l in open(ids_file) if l.strip()][PART::NPARTS]
todo = [i for i in ids if i not in done]
q = queue.Queue(); [q.put(i) for i in todo]
start = time.time(); deadline = start + MINUTES * 60
lock = threading.Lock(); state = {"in_row": 0, "stopped": None, "new": 0, "subs": 0, "vids": 0, "refused": 0}
for line in (open(OUT) if os.path.exists(OUT) else []):
    r = json.loads(line); state["subs"] += r.get("subs") is not None; state["vids"] += r.get("videos") is not None
outf = open(OUT, "a")

def work():
    while state["stopped"] is None and time.time() < deadline:
        try: cid = q.get_nowait()
        except queue.Empty: return
        rec = {"id": cid, "v": 2}; refused = False
        try:
            for attempt in range(3):
                req = urllib.request.Request(f"https://www.youtube.com/channel/{cid}?hl=en&gl=US", headers=HDR)
                with urllib.request.urlopen(req, timeout=20) as r:
                    html = r.read().decode("utf-8", "replace"); final = r.geturl()
                if "google.com/sorry" in final or "consent." in final:
                    refused = True; break
                rec["subs"], rec["videos"], why = header_counts(html)
                rec.pop("note", None)
                if why: rec["note"] = why
                if why not in ("no_initial_data", "bad_json"): break
                time.sleep(1)
        except urllib.error.HTTPError as e:
            if e.code == 404: rec["note"] = "gone"
            else: refused = True; rec["note"] = f"http{e.code}"
        except Exception as e:
            refused = True; rec["note"] = type(e).__name__
        with lock:
            if refused:
                # not written: a refused channel stays to do (retried on resume / by the API)
                state["refused"] += 1; state["in_row"] += 1
                if state["in_row"] >= STOP_AFTER and state["stopped"] is None:
                    state["stopped"] = f"{STOP_AFTER} refusals in a row (last: {rec.get('note', 'redirect')})"
                    print("STOP:", state["stopped"], flush=True)
                continue
            state["in_row"] = 0; state["new"] += 1
            state["subs"] += rec.get("subs") is not None; state["vids"] += rec.get("videos") is not None
            done.add(cid); outf.write(json.dumps(rec) + "\n")

SUB_EDGES = [1, 10, 100, 1000, 10000, 100000, 1000000, 10000000]   # bins: 1-9, 10-99, ... 10M+
VID_EDGES = [1, 10, 50, 100, 500, 1000, 5000]                      # bins: 1-9, 10-49, ... 5k+

def bins(vals, edges):
    c = [0] * len(edges)
    for v in vals:
        if v is None or v < edges[0]: continue
        i = 0
        while i + 1 < len(edges) and v >= edges[i + 1]: i += 1
        c[i] += 1
    return c

ips = [x for x in (prev_prog.get("ip_history") or []) if x] + ([RUNNER_IP] if RUNNER_IP else [])

def save(final=False):
    with lock:
        outf.flush(); n_done = len(done); st = dict(state)
    subs_vals, vid_vals, zero_s, zero_v = [], [], 0, 0
    for line in open(OUT):
        r = json.loads(line); s, v = r.get("subs"), r.get("videos")
        if s is not None: subs_vals.append(s); zero_s += s == 0
        if v is not None: vid_vals.append(v); zero_v += v == 0
    el = max(time.time() - start, 1)
    hist = (prev_prog.get("history") or [])[-200:] + [{"t": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "done": n_done}]
    prog = {"saved_at": hist[-1]["t"], "part": f"{PART}/{NPARTS}", "total": len(ids), "done": n_done,
            "todo": len(ids) - n_done, "with_subs": st["subs"], "with_videos": st["vids"],
            "refused": st["refused"], "ip": RUNNER_IP, "ip_history": ips, "per_hour_now": round(st["new"] / el * 3600), "threads": THREADS,
            "hist": {"subs_edges": SUB_EDGES, "subs": bins(subs_vals, SUB_EDGES), "subs_zero": zero_s,
                     "videos_edges": VID_EDGES, "videos": bins(vid_vals, VID_EDGES), "videos_zero": zero_v},
            "state": ("stopped: " + st["stopped"]) if st["stopped"] else ("finished" if n_done >= len(ids) else ("ended" if final else "running")),
            "history": hist}
    prev_prog["history"] = hist
    d = "save"; subprocess.run(["rm", "-rf", d]); os.makedirs(d)
    with open(OUT, "rb") as f, gzip.open(f"{d}/out.jsonl.gz", "wb") as g: g.write(f.read())
    json.dump(prog, open(f"{d}/progress.json", "w"))
    git("init", "-q", "-b", BRANCH, cwd=d); git("add", "-A", cwd=d)
    git("-c", "user.name=stats", "-c", "user.email=stats@local", "commit", "-qm", f"stats p{PART+1}: {n_done}/{len(ids)}", cwd=d)
    for attempt in range(3):
        r = git("push", "-qf", url, BRANCH, cwd=d)
        if r.returncode == 0: break
        time.sleep(5)
    print(json.dumps({k: v for k, v in prog.items() if k != "history"}), flush=True)

ts = [threading.Thread(target=work, daemon=True) for _ in range(THREADS)]
[t.start() for t in ts]
last = time.time()
while any(t.is_alive() for t in ts):
    time.sleep(2)
    if time.time() - last >= SAVE_SEC:
        save(); last = time.time()
    if time.time() > deadline + 60: break   # a stuck fetch can't hold the run past the deadline
save(final=True)
outf.close()
