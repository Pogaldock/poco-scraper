#!/usr/bin/env python3
"""Print a progress summary (JSON) for a discovery output folder.
Keeps a short history (time, phrases done, channels) across saves, carried in
the previous progress.json that the resume step restores, so a dashboard can
work out real speed and an ETA."""
import json, os, sys, time, zlib
d = sys.argv[1] if len(sys.argv) > 1 else "out"
def ld(f, dflt):
    try:
        return json.load(open(os.path.join(d, f)))
    except Exception:
        return dflt
ch, done, ph = ld("channels.json", {}), ld("terms_done.json", []), ld("phrases.json", {})
prev = ld("progress.json", {})
part = ld("part.json", {"k": 0, "n": 1})
done_set = set(done)
now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
hist = (prev.get("history") or [])[-287:]          # ~2 days at one save per 10 min
point = {"t": now, "done": len(done), "channels": len(ch)}
if not hist or hist[-1]["done"] != point["done"] or hist[-1]["channels"] != point["channels"]:
    hist.append(point)
out = {
    "saved_at": now,
    "channels": len(ch),
    "channels_with_subs": sum(1 for v in ch.values() if v.get("subs") is not None),
    "phrases_done": len(done),
    # Total = done so far + what is left in THIS run's part (a split shard is
    # finished when its own half is empty, not when every phrase is done).
    "phrases_total": len(done) + sum(1 for v in ph.values() for p in v if p not in done_set
                                     and (part["n"] <= 1 or zlib.crc32(p.encode("utf-8")) % part["n"] == part["k"])),
    "part": f'{part["k"]}/{part["n"]}',
    "phrases_per_niche": {k: len(v) for k, v in ph.items()},
    "history": hist,
}
print(json.dumps(out, indent=1))
