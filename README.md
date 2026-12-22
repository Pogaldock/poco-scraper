# poco-scraper

> **READ FIRST, before touching yt-dlp or this runner:** [`docs/poco-scraper-paper.pdf`](docs/poco-scraper-paper.pdf)
> (source: `docs/poco-scraper-paper.tex`). It records every failure we already solved and how:
> subtitle 429s, the phantom process killer, the burned login (22 Dec 2026), the JS runtime
> (`--js-runtimes node`), read-only cookies with one copy per run, never `--no-warnings`,
> and the one-word restart `poco`. Add each new incident to it.


An always-on phone node that downloads videos, archives them to Drive, and
produces lightweight, analysable artifacts (contact sheets + transcripts +
public metadata) into this repo. The repo doubles as the remote-control plane.

## Privacy (this repo is PUBLIC)

Only non-personal, public-video-derived data is ever committed:

- `library/<id>/meta.json` — public video metadata (title, counts, date…)
- `library/<id>/sheet_*.jpg` — contact sheets (frames, with timestamps)
- `library/<id>/transcript.txt` — transcript (added by the transcribe workflow)
- `status/heartbeat.json`, `logs/` — sanitised runner status (no IP/account/paths)

Everything secret or identifying lives ONLY in `runner/config.env` (gitignored):
GitHub token, Google Drive account, ntfy topic. The full video files go to
**Google Drive, never here**, and the id→Drive mapping stays local
(`runner/drive_index.local.json`, gitignored). The runner commits an explicit
path whitelist, never `git add -A`.

## How it flows

```
 phone: yt-dlp download -> Drive archive -> ffmpeg contact sheets + audio
        -> commit light artifacts -> poll queue/ + commands/ every 30s
 Actions (free, public repo): transcribe audio.opus -> commit transcript.txt
```

## Queue a job

Drop a JSON file in `queue/` (the phone picks it up within ~30s):

```json
{ "url": "https://www.youtube.com/watch?v=..." }
```
or a whole channel's latest N:
```json
{ "channel": "https://www.youtube.com/@handle/videos", "limit": 20 }
```

## Remote control / diagnosis

- **Status:** read `status/heartbeat.json` and `logs/`.
- **Run a fix remotely:** drop `commands/<name>.sh`; the phone runs it next poll
  and writes sanitised output to `commands/out/<name>.out`. This is the whole
  remote-control surface, no inbound connection to the phone is needed.

## Setup (on the Poco)

1. Install **Termux** and **Termux:Boot** from F-Droid.
2. In Termux run:
   ```
   curl -fsSL https://raw.githubusercontent.com/Pogaldock/poco-scraper/main/bootstrap.sh | bash
   ```
3. Follow its 6 prompts (GitHub token, Drive login, ntfy topic). Done.
4. In GitHub, set this repo to **Public** (Settings → General → Danger Zone →
   Change visibility) so the transcribe workflow gets unlimited minutes.

No root, no bootloader unlock required.
