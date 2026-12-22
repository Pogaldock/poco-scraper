#!/usr/bin/env python3
"""Channel discovery for the viral survey. Uses NO YouTube API quota.

Pipeline per sub-niche:
  seed terms -> YouTube autocomplete (expands each seed into real search phrases)
  -> for every phrase: channel search (channels directly, with subscriber counts)
                     + video search (channels that actually rank, with video views)
  -> one merged channel table, resumable, deduped.

Outputs (all JSON / JSONL, human-readable):
  out/channels.json   channel_id -> {name, subs, sub_niches, terms, hits, video_views}
  out/terms_done.json phrases already searched (so a rerun never repeats work)
  out/log.jsonl       one line per request: what, ok/error, real error text

Usage:  python3 discover.py config.json [--max-terms N] [--max-minutes M] [--niches a,b] [--out DIR]
"""
import zlib
import json, os, random, re, subprocess, sys, time, urllib.parse, urllib.request

CHANNEL_FILTER = "EgIQAg%253D%253D"   # YouTube search filter: type = channel

def load(path, default):
    try:
        with open(path) as f:
            return json.load(f)
    except (FileNotFoundError, json.JSONDecodeError):
        return default

def save(path, obj):
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(obj, f, indent=1, ensure_ascii=False)
    os.replace(tmp, path)   # atomic: a crash never leaves a half-written file

def log(entry):
    entry["ts"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    with open(os.path.join(OUT, "log.jsonl"), "a") as f:
        f.write(json.dumps(entry, ensure_ascii=False) + "\n")

def pause(cfg):
    time.sleep(random.uniform(cfg["sleep_min"], cfg["sleep_max"]))

def autocomplete(term, cfg):
    """YouTube's own suggestions for a phrase. Returns a list of phrases."""
    q = urllib.parse.quote(term)
    url = ("https://suggestqueries-clients6.youtube.com/complete/search"
           f"?client=youtube&ds=yt&hl={cfg['hl']}&gl={cfg['gl']}&q={q}")
    try:
        raw = urllib.request.urlopen(url, timeout=20).read().decode("utf-8", "replace")
        # Response is JSONP: window.google.ac.h([...]) -> strip the wrapper
        body = raw[raw.index("(") + 1: raw.rindex(")")]
        sugg = [s[0] for s in json.loads(body)[1]]
        log({"what": "autocomplete", "term": term, "ok": True, "n": len(sugg)})
        return sugg
    except Exception as e:
        log({"what": "autocomplete", "term": term, "ok": False, "error": repr(e)[:300]})
        return []

def ytdlp_json(target, limit):
    """Flat (no download) listing of a search. Returns entries, or None on error."""
    cmd = ["yt-dlp", "--flat-playlist", "--no-warnings", "-J",
           "--socket-timeout", "30", "--extractor-retries", "3",
           "--playlist-end", str(limit), target]
    p = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    if p.returncode != 0:
        return None, p.stderr.strip()[-500:]   # keep the REAL error text
    try:
        return json.loads(p.stdout).get("entries") or [], ""
    except json.JSONDecodeError as e:
        return None, f"bad json: {e}"

def add_channel(chans, cid, name, niche, term, subs=None, views=None, ch=None, vid=None):
    """Merge everything a search result tells us about a channel.
    ch  = a channel-search entry (handle, description, verified, subs, avatar)
    vid = a video-search entry (one of its videos that ranked: id, title, views,
          duration, upload time, live status, description snippet)
    Old saves without the newer keys are upgraded in place (setdefault)."""
    if not cid or not cid.startswith("UC"):
        return
    c = chans.setdefault(cid, {})
    for k, v in (("name", name), ("subs", None), ("sub_niches", []), ("terms", []),
                 ("hits", 0), ("video_views", []), ("handle", None), ("url", None),
                 ("description", None), ("verified", None), ("avatar", None),
                 ("videos", {}), ("first_seen", None), ("found_via", [])):
        c.setdefault(k, v)
    if name and not c["name"]:
        c["name"] = name
    if subs is not None:
        c["subs"] = subs
    if niche not in c["sub_niches"]:
        c["sub_niches"].append(niche)
    if term not in c["terms"] and len(c["terms"]) < 40:
        c["terms"].append(term)
    c["hits"] += 1
    if not c["first_seen"]:
        c["first_seen"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    if ch:
        if "channel_search" not in c["found_via"]:
            c["found_via"].append("channel_search")
        c["handle"] = ch.get("uploader_id") or c["handle"]
        c["url"] = ch.get("uploader_url") or ch.get("channel_url") or c["url"]
        c["description"] = (ch.get("description") or c["description"] or "")[:1000] or None
        if ch.get("channel_is_verified") is not None:
            c["verified"] = ch.get("channel_is_verified")
        th = ch.get("thumbnails") or []
        if th:
            c["avatar"] = th[-1].get("url")
    if vid:
        if "video_search" not in c["found_via"]:
            c["found_via"].append("video_search")
        if not c["handle"]:
            c["handle"] = vid.get("uploader_id")
        if not c["url"]:
            c["url"] = vid.get("uploader_url") or vid.get("channel_url")
        if c["verified"] is None and vid.get("channel_is_verified") is not None:
            c["verified"] = vid.get("channel_is_verified")
        vidid = vid.get("id")
        if vidid and vidid not in c["videos"] and len(c["videos"]) < 60:
            c["videos"][vidid] = {
                "title": vid.get("title"),
                "views": vid.get("view_count"),
                "duration": vid.get("duration"),
                "uploaded": vid.get("timestamp") or vid.get("release_timestamp"),
                "live_status": vid.get("live_status"),
                "availability": vid.get("availability"),
                "description": (vid.get("description") or "")[:300] or None,
                "found_by": term,
            }
    if views is not None and len(c["video_views"]) < 60:
        c["video_views"].append(views)

def search_term(term, niche, chans, cfg):
    ok = True
    # 1) channel search: channels directly, with subscriber counts
    q = urllib.parse.quote_plus(term)
    url = f"https://www.youtube.com/results?search_query={q}&sp={CHANNEL_FILTER}"
    entries, err = ytdlp_json(url, cfg["channels_per_term"])
    log({"what": "channel_search", "term": term, "ok": entries is not None,
         "n": len(entries or []), "error": err or None})
    if entries is None:
        ok = False
    for e in entries or []:
        add_channel(chans, e.get("channel_id") or e.get("id"), e.get("title"),
                    niche, term, subs=e.get("channel_follower_count"), ch=e)
    pause(cfg)
    # 2) video search: who actually ranks for this phrase, with video views
    entries, err = ytdlp_json(f"ytsearch{cfg['videos_per_term']}:{term}",
                              cfg["videos_per_term"])
    log({"what": "video_search", "term": term, "ok": entries is not None,
         "n": len(entries or []), "error": err or None})
    if entries is None:
        ok = False
    for e in entries or []:
        add_channel(chans, e.get("channel_id"), e.get("channel"), niche, term,
                    views=e.get("view_count"), vid=e)
    pause(cfg)
    return ok

def in_part(phrase, k, n):
    """Stable split of phrases into n parts (same answer on every machine/run)."""
    return n <= 1 or zlib.crc32(phrase.encode("utf-8")) % n == k

def main():
    global OUT
    cfg = load(sys.argv[1], None)
    if not cfg:
        sys.exit("config missing or invalid JSON")
    max_terms = int(sys.argv[sys.argv.index("--max-terms") + 1]) if "--max-terms" in sys.argv else 10**9
    OUT = sys.argv[sys.argv.index("--out") + 1] if "--out" in sys.argv else cfg.get("out_dir", "out")
    os.makedirs(OUT, exist_ok=True)
    chans = load(os.path.join(OUT, "channels.json"), {})
    done = set(load(os.path.join(OUT, "terms_done.json"), []))
    fails_in_row, n = 0, 0
    max_minutes = float(sys.argv[sys.argv.index("--max-minutes") + 1]) if "--max-minutes" in sys.argv else 1e9
    t0 = time.time()
    raw = sys.argv[sys.argv.index("--niches") + 1] if "--niches" in sys.argv else ""
    # Optional split "a,b@k/n": this run only searches the phrases whose stable hash
    # lands in part k of n, so 2+ runners can share one shard with zero overlap
    # (added 22 Dec 2026 to split the slowest shards s3/s6 across new runners).
    raw, part = (raw.split("@", 1) + [""])[:2] if "@" in raw else (raw, "")
    pk, pn = (int(x) for x in part.split("/")) if part else (0, 1)
    save(os.path.join(OUT, "part.json"), {"k": pk, "n": pn})
    only = [x for x in raw.split(",") if x.strip()] or None   # blank --niches = all

    # Phase 1: build the phrase list (cheap autocomplete calls), saved so a rerun
    # skips straight to searching. Every seed is expanded with each suffix
    # ("", "how", "why", a..z ...); autocomplete only returns phrases that START
    # with what we typed, so relevance comes from the seed itself, no blocklist.
    ppath = os.path.join(OUT, "phrases.json")
    phrases = load(ppath, {})
    for niche, seeds in cfg["sub_niches"].items():
        if only and niche not in only:
            continue
        if niche in phrases:
            continue
        lst = []
        for s in seeds:
            if s not in lst:
                lst.append(s)
            for suffix in cfg["expand_suffixes"]:
                for p in autocomplete(f"{s} {suffix}".rstrip() + " ", cfg):
                    if p not in lst:
                        lst.append(p)
                time.sleep(random.uniform(cfg["ac_sleep_min"], cfg["ac_sleep_max"]))
        phrases[niche] = lst
        save(ppath, phrases)
        print(f"[{niche}] {len(lst)} phrases", flush=True)

    # Phase 2: search every phrase. Niches are interleaved (round-robin) so a
    # partial run is balanced across sub-niches instead of all-FPV-first.
    queues = {n: [p for p in ps if p not in done and in_part(p, pk, pn)] for n, ps in phrases.items()
              if not only or n in only}
    while any(queues.values()) and n < max_terms and time.time() - t0 < max_minutes * 60:
        for niche in list(queues):
            if not queues[niche] or n >= max_terms or time.time() - t0 >= max_minutes * 60:
                continue
            term = queues[niche].pop(0)
            ok = search_term(term, niche, chans, cfg)
            n += 1
            done.add(term)
            save(os.path.join(OUT, "channels.json"), chans)
            save(os.path.join(OUT, "terms_done.json"), sorted(done))
            print(f"[{niche}] {term!r}: channels so far {len(chans)}", flush=True)
            fails_in_row = 0 if ok else fails_in_row + 1
            if fails_in_row >= cfg["stop_after_fails"]:
                # Stop and leave the real errors in log.jsonl instead of hammering.
                sys.exit(f"stopped: {fails_in_row} failed terms in a row; read {OUT}/log.jsonl")
    print(f"done: {n} terms searched, {len(chans)} channels total")

if __name__ == "__main__":
    main()
