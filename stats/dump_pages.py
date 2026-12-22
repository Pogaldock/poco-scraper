#!/usr/bin/env python3
"""Save a few raw channel pages (home + about via the page's own data) to see where the header numbers sit."""
import sys, urllib.request
HDR = {"User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Safari/537.36",
       "Accept-Language": "en-US,en;q=0.9", "Cookie": "CONSENT=YES+1; SOCS=CAI"}
for cid in sys.argv[1:]:
    for tab in ["", "/videos"]:
        req = urllib.request.Request(f"https://www.youtube.com/channel/{cid}{tab}?hl=en&gl=US", headers=HDR)
        open(f"page-{cid}{tab.replace('/','-')}.html", "wb").write(urllib.request.urlopen(req, timeout=20).read())
