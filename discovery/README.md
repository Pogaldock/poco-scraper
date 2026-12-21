# Channel discovery (no API quota)

Dev tool, tested in the cloud sandbox 21 Dec 2026. Not wired into the node yet.

`python3 discover.py config.json [--max-terms N]`

Seeds per sub-niche in config.json -> YouTube autocomplete -> channel search + video search per phrase -> out/channels.json (resumable).

Test run: 6 phrases -> 416 channels, 0 errors, 161 s.
