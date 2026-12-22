#!/usr/bin/env python3
"""Build the starting state for a pooled re-split (22 Dec 2026).

Combines several shard folders (phrases.json + terms_done.json each) into ONE state:
every sub-niche's phrase list (union, order kept) and every phrase already searched
(union). Each pool runner starts from this state with `--niches <all>@k/n`, so it
skips everything already done and only searches its own 1/n of what is left.
channels.json starts empty: channels found so far stay in the old shard branches and
the merge reads those too (discovery/archived_shards.json).

Usage: make_pool.py OUT_DIR N SHARD_DIR [SHARD_DIR ...]
"""
import json, os, sys, zlib
out, n, dirs = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
phrases, done = {}, set()
for d in dirs:
    ph = json.load(open(os.path.join(d, "phrases.json")))
    for niche, lst in ph.items():
        if niche == "relaunch_test":
            continue
        cur = phrases.setdefault(niche, [])
        seen = set(cur)
        cur.extend(p for p in lst if p not in seen and not seen.add(p))
    done |= set(json.load(open(os.path.join(d, "terms_done.json"))))
os.makedirs(out, exist_ok=True)
json.dump(phrases, open(os.path.join(out, "phrases.json"), "w"))
json.dump(sorted(done), open(os.path.join(out, "terms_done.json"), "w"))
json.dump({}, open(os.path.join(out, "channels.json"), "w"))
open(os.path.join(out, "log.jsonl"), "w").close()
rem = [p for lst in phrases.values() for p in lst if p not in done]
parts = [sum(1 for p in rem if zlib.crc32(p.encode("utf-8")) % n == k) for k in range(n)]
print(json.dumps({"niches": sorted(phrases), "phrases": sum(len(v) for v in phrases.values()),
                  "done": len(done), "left": len(rem), "parts": parts}))
