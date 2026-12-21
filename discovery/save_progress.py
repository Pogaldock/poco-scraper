#!/usr/bin/env python3
"""Print a small progress summary (JSON) for a discovery output folder."""
import json, os, sys, time
d = sys.argv[1] if len(sys.argv) > 1 else "out"
def ld(f, dflt):
    try:
        return json.load(open(os.path.join(d, f)))
    except Exception:
        return dflt
ch, done, ph = ld("channels.json", {}), ld("terms_done.json", []), ld("phrases.json", {})
print(json.dumps({
    "saved_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    "channels": len(ch),
    "channels_with_subs": sum(1 for v in ch.values() if v.get("subs") is not None),
    "phrases_done": len(done),
    "phrases_total": sum(len(v) for v in ph.values()),
    "phrases_per_niche": {k: len(v) for k, v in ph.items()},
}, indent=1))
