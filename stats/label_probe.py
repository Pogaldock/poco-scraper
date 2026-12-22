#!/usr/bin/env python3
"""Probe (22 Dec 2026): for each channel ID, record what YouTube's page actually says:
final URL, status, whether ytInitialData exists, every accessibility label in the header,
alerts, and the page <title>. Used to audit the parser before a full run."""
import json, re, sys, urllib.request, urllib.error
HDR = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
       "Accept-Language": "en-US,en;q=0.9", "Cookie": "CONSENT=YES+1; SOCS=CAI"}
INIT = re.compile(r"var ytInitialData = (\{.*?\});</script>", re.S)
groups = json.load(open(sys.argv[1])); out = []
for g, ids in groups.items():
    for cid in ids:
        rec = {"group": g, "id": cid}
        try:
            req = urllib.request.Request(f"https://www.youtube.com/channel/{cid}?hl=en&gl=US", headers=HDR)
            with urllib.request.urlopen(req, timeout=20) as r:
                html = r.read().decode("utf-8", "replace"); rec["status"] = r.status; rec["final"] = r.geturl()
            rec["title"] = (re.search(r"<title>([^<]*)", html) or [None, None])[1]
            m = INIT.search(html); rec["has_init"] = bool(m)
            if m:
                d = json.loads(m.group(1)); hdr = json.dumps(d.get("header", {}))
                rec["header_keys"] = list(d.get("header", {}).keys())
                rec["labels"] = re.findall(r'"accessibilityLabel":\s*"([^"]{1,120})"', hdr)[:8]
                rec["alerts"] = re.findall(r'"text":\s*"([^"]{1,160})"', json.dumps(d.get("alerts", [])))[:3]
            else:
                rec["snippet"] = re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", html))[:300]
        except urllib.error.HTTPError as e:
            rec["status"] = e.code
        except Exception as e:
            rec["status"] = 0; rec["err"] = type(e).__name__
        out.append(rec)
json.dump(out, open("probe.json", "w"), indent=1)
print(len(out), "probed")
