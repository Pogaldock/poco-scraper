#!/usr/bin/env python3
"""Merge every shard's channels into one dataset.
Usage: python3 merge.py OUTDIR shard_dir1 shard_dir2 ...
Each shard dir holds channels.json(.gz). A channel found by several shards is
combined: sub-niches/terms/found_via unioned, hits summed, videos unioned,
subs/handle/description taken from whichever shard has them."""
import gzip, json, os, sys

def load(d):
    for name, op in (("channels.json.gz", gzip.open), ("channels.json", open)):
        p = os.path.join(d, name)
        if os.path.exists(p):
            with op(p, "rt") as f:
                return json.load(f)
    return {}

out, dirs = sys.argv[1], sys.argv[2:]
merged = {}
for d in dirs:
    for cid, c in load(d).items():
        m = merged.get(cid)
        if m is None:
            merged[cid] = c
            continue
        for k in ("sub_niches", "terms", "found_via"):
            for x in c.get(k) or []:
                if x not in m.setdefault(k, []):
                    m[k].append(x)
        m["hits"] = m.get("hits", 0) + c.get("hits", 0)
        m.setdefault("videos", {}).update(c.get("videos") or {})
        m.setdefault("video_views", []).extend(c.get("video_views") or [])
        for k in ("subs", "handle", "url", "description", "verified", "avatar", "name"):
            if m.get(k) in (None, "") and c.get(k) not in (None, ""):
                m[k] = c[k]
        if c.get("first_seen") and (not m.get("first_seen") or c["first_seen"] < m["first_seen"]):
            m["first_seen"] = c["first_seen"]
os.makedirs(out, exist_ok=True)
with gzip.open(os.path.join(out, "channels_merged.json.gz"), "wt") as f:
    json.dump(merged, f, ensure_ascii=False)
niche_counts = {}
for c in merged.values():
    for n in c.get("sub_niches") or []:
        niche_counts[n] = niche_counts.get(n, 0) + 1
summary = {"channels": len(merged),
           "with_subs": sum(1 for c in merged.values() if c.get("subs") is not None),
           "with_handle": sum(1 for c in merged.values() if c.get("handle")),
           "videos_recorded": sum(len(c.get("videos") or {}) for c in merged.values()),
           "per_niche": dict(sorted(niche_counts.items(), key=lambda kv: -kv[1])),
           "shards": dirs}
json.dump(summary, open(os.path.join(out, "summary.json"), "w"), indent=1)
print(json.dumps(summary, indent=1))
