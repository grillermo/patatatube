# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

PatataTube — a self-hosted "watch later" for videos. A FastAPI backend downloads Twitter/X and YouTube videos, re-encodes them to iOS-compatible MP4, and serves them via both a server-rendered HTML page (a PWA) and a JSON API. A native SwiftUI iPad app (`ios/`) consumes the JSON API.

## Commands

### Backend (Python, repo root)

```bash
./serve                              # run dev server on :3050 with reload (uses python_env/ venv)
python -m pytest tests/              # run all tests
python -m pytest tests/test_api.py   # one file
python -m pytest tests/test_api.py::test_upload_success   # one test
```

- No `pytest.ini`/`pyproject.toml`. Async tests are marked individually with `@pytest.mark.asyncio` (no global asyncio mode), so new async tests must carry that marker.
- Run the suite with `MEDIA_ROOT=.` if `.env` points `MEDIA_ROOT` elsewhere: a handful of tests 404 for an unrelated fixture mismatch under an external `MEDIA_ROOT` and can mask a real regression behind that same-looking failure.
- The venv is `python_env/` (gitignored, not checked in). `./serve` hardcodes `python3.13 python_env/bin/uvicorn`. Create it and `pip install -r requirements.txt` before first run.
- `.env` holds `UPLOAD_TOKEN` (see `.env.example`). Loaded via `python-dotenv`.
- **`./serve` runs everything in the tmux session `patatatube-server`**, one pane each for `caddy`, `convert` and `web` (found by the pane option `@serve_role`). Rerunning it stops what those panes run and respawns them in place, then reclaims `$PORT` and stops any stray `converter.py`/`caddy_access.py` outside them, so a second run replaces the first. It switches to (or attaches) the session when done.
- **Debugging: read `log/backend.log`.** `./serve` mirrors every labeled stream (`dev`/`web`/`caddy`/`access`/`app`/`convert`) to it, uncolored, alongside the terminal output. Same interleaved view, persisted. Override path with `LOG_FILE=...` (dir is gitignored).

### iOS (`ios/`)

```bash
cd ios/PatataTube && xcodegen generate && open PatataTube.xcodeproj   # project.pbxproj is generated from project.yml
cd ios/PatataTubeKit && swift build                                   # build the logic package standalone
cd ios/PatataTubeKit && swift test                                    # debug: DEVLOG on
cd ios/PatataTubeKit && swift test -c release                         # release: DEVLOG off (silence guarantee)
for f in scripts/deploy/test/*_test.rb; do ruby "$f"; done             # deploy helper tests (repo root)

# app target's own tests (SwiftUI/UIKit; swift-testing + ViewInspector)
cd ios/PatataTube && xcodebuild -project PatataTube.xcodeproj -scheme PatataTube \
  -destination "platform=iOS Simulator,id=$(xcrun simctl list devices available | grep -m1 -o '[0-9A-F-]\{36\}')" test
```

See `ios/README.md` for the full manual test checklist.

**Never run the iOS tests unless explicitly asked.** Neither `swift test` nor
`xcodebuild ... test`. They take many minutes on this machine and are the
user's call to start, not an agent's. Ship the change and say which tests
*would* cover it; wait to be asked before running any of them. The rest of this
section documents how to run them **when asked**.

Run **both** `swift test` invocations when touching `DevLog` — the two
configurations exercise opposite halves of the gating (see below).

**There are two iOS test targets, and only one of them is `swift test`.**
`ios/PatataTube/Tests/*.swift` (target `PatataTubeTests`, 73 tests) only ever
builds through `xcodebuild`, so it silently rots: a stale call there breaks the
*test* build while `xcodebuild ... build` and `./deploy` keep succeeding. It sat
broken for four days that way (`docs/player-view-controller-tests-broken.md`).
Run it whenever you touch `ios/PatataTube/Sources/`.

- `build`/`build-for-testing` differ on destinations: `generic/platform=iOS
  Simulator` is fine for `build`, rejected by anything that runs tests, and
  named destinations (`name=iPad Pro 13-inch (M4)`) fail on this machine. Use a
  concrete udid from `xcrun simctl list devices available`.
- **Only two simulators exist on this machine** — `iPhone 16e`
  (`08D1BCF0-862E-44C7-9A2B-3EF107A4FB69`) and `iPad mini (A17 Pro)`
  (`C0D83EFE-4F6C-4324-8743-6F77259BE12C`), both on iOS 26.3. Every other
  device was deleted to reclaim disk. Do not create new ones: pick one of these
  two, by udid. Older docs and `.superpowers/` reports name `iPhone 17 Pro`;
  that device is gone and those commands will fail as written.
- **Run the whole target, not a filtered suite.** `-only-testing:` on
  `EpisodesDownloadAllViewTests` hangs indefinitely; the same tests pass in ~1s
  in a full run.
- ViewInspector reaches an `@EnvironmentObject` by writing sentinel bytes at
  guessed offsets inside a copy of the view struct. On a big view it guesses
  into a refcounted field and **segfaults the whole test process** — which no
  `withKnownIssue` can absorb. That is why
  `normalAndSleepPlayersBothContainTheOrientationOverlay` is `.disabled`. New
  tests that inspect a large SwiftUI view are the risk here.

- Pre-existing, unrelated: the full parallel `swift test` run prints a
  `Fatal error: Index out of range` from the swift-testing suites. It reproduces
  on a clean checkout. A full parallel run can also show other pre-existing
  flaky test failures (e.g. in `VideoStoreTests`) that don't reproduce under
  filtered/targeted runs — don't take a full-suite failure alone as a
  regression signal; re-run the specific test(s) filtered before concluding
  something broke.

### Debugging the iOS app: read `log/ios.jsonl`

Instrumented builds emit structured JSONL — one JSON object per line, fields in
a fixed order: `ts`, `seq`, `kind`, `msg`, `src`, `fn`, `session`, `meta`.
`kind` is one of `tap` `nav` `play` `proxy` `cache` `download` `net` `state`
`error` `lifecycle`. `session` identifies one app run; `seq` is monotonic within
it, so ordering survives batching. A `lifecycle` record with `meta.dropped`
marks records discarded to ring-buffer overflow — a gap in `seq` is never
silent.

- **Simulator**: the app writes straight to the host path in the
  `PATATATUBE_DEV_LOG` scheme env var (`log/ios.jsonl`). Launching outside
  Xcode needs `SIMCTL_CHILD_PATATATUBE_DEV_LOG=...` on `xcrun simctl launch`.
- **Device**: there is no host path, so the app batches records to
  `POST /api/devlog` (Bearer `UPLOAD_TOKEN`) and `devlog.py` appends them to the
  same file, rotating to `ios.jsonl.1` at 32 MB. Nothing is recorded until
  `DevLog.connect` gets credentials — `AppModel` calls it at init and on save.
  A `./deploy --devlog` build instead carries `PatataTubeDevLogURL` in
  Info.plist and sends to `scripts/devlog/server.py` on the Mac (port 19485,
  `log/devlog.jsonl`, uploads from `DevLog.upload` in `log/screens/`); that
  endpoint takes precedence over `DevLog.connect`'s backend sink.

`./serve` truncates `log/ios.jsonl` (and drops `ios.jsonl.1`) on every start,
exactly like `log/backend.log`, so a run's iOS and server logs cover the same
window. Override the path with `IOS_LOG_FILE=...`. **A restart discards the
previous run's records** — copy the file elsewhere before restarting if a
reproduction is still being analysed.

```bash
tail -n 300 log/ios.jsonl
grep '"kind":"error"' log/ios.jsonl | tail -30
jq -c 'select(.meta.video_id=="812")' log/ios.jsonl              # one video's whole story
jq -c 'select(.kind=="play" or .kind=="proxy" or .kind=="cache")' log/ios.jsonl
```

**All of it is compiled out unless the `DEVLOG` condition is set, so a normal
release logs nothing.** Add call sites with `DevLog.event` / `DevLog.error` /
`View.logTap` — never `print`. Both arguments are `@autoclosure`, so with the
flag off nothing is even interpolated; keep `meta` values cheap anyway
(precomputed, no filesystem walks) since they *do* run when it is on.

Getting `DEVLOG` set is the fiddly part, and it is deliberately independent of
`DEBUG` — the build that misbehaves is the Release `.ipa` AltStore sideloads:

- **Debug** (Xcode Run, Simulator): on automatically. The app target gets it
  from `settings.configs.Debug` in `project.yml`; **PatataTubeKit gets it from
  its own `Package.swift`** — an Xcode project-level setting does not reach
  SwiftPM package targets, and most instrumented code lives in the package.
  Both are needed. The cache's own records come from the media-cache package,
  which needs no flag: `DevLog` is installed as its logger only when `DEVLOG`
  is on.
- **Release**: off, unless built via `./deploy --devlog` (`--instrumented` is
  the old name, still accepted), which passes
  `SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) DEVLOG'` on the
  `xcodebuild` command line — the one place that does reach every target.

`DevLog` never propagates its own failures into the code it observes: emission
only takes a lock and appends to a bounded ring buffer, all I/O happens later on
a utility queue, and overflow drops records rather than applying backpressure to
the playback path. Keep it that way — this app has already shipped a main-thread
hang from a synchronous `NSFileHandle.write` (`VideoStore.swift:100`, Sentry
PATATATUBE-2). Records carry ids, statuses, byte counts and error codes only —
never bearer tokens, never response bodies.

The backend also prints a stream-permit gauge to `log/backend.log` —
`[stream] +1 <file> active=N/16`, `-1`, and `[stream] saturated: …` when
`/videos/{id}/stream`'s semaphore is fully held. Those permits are held for the
*entire* response body, so comparing that gauge against the app's
`gate acquired`/`gate released` records is how download-storm starvation gets
confirmed.

Design, the full list of instrumented call sites, and a hypothesis → evidence
map for the intermittent-playback investigation:
`docs/ios-devlog-instrumentation-plan.md` (§7).

## Architecture

### Request → download → serve flow

1. `POST /upload` (or `/api/videos` paths) — `main.py` classifies the URL (`_classify_url`) into `twitter` or `youtube`, inserts a `queued` row via `db.add_video`, and schedules `downloader.download_video` as a FastAPI `BackgroundTask`.
2. A YouTube **playlist** URL (`/playlist?list=…`, on `youtube.com`,
   `m.youtube.com` or `music.youtube.com`) classifies as `youtube_playlist` and
   takes a different route: no row is inserted, `body.group_id` is ignored, and
   `downloader.import_playlist` runs as a BackgroundTask. It calls
   `yt-dlp --flat-playlist -J` once, creates a **new** group named after the
   playlist title (`name` slugified, suffixed `-2`, `-3`… on collision — an
   existing group is never reused), inserts one row per entry, and downloads
   them **sequentially**. An entry that's already a completed `youtube` video
   elsewhere is *not* re-downloaded — it's moved into the new group via
   `db.set_video_group`, so a video already in another group can end up moved
   into this one. `watch?v=X&list=Y` is deliberately *not* a playlist:
   shared links routinely carry a Mix id nobody meant to hand over. The
   response is `202 {"status": "queued", "playlist": "<list_id>"}` — no ids,
   because neither the group nor the rows exist yet; clients poll
   `/api/groups`. A failed or empty playlist creates nothing and is only
   visible in `log/backend.log`.
3. `downloader.py` runs the download off the event loop: **pybalt** for Twitter/X, **yt-dlp** (`--cookies-from-browser`) for YouTube — a run that fails with a cookie-decryption/lock error (Chrome rotates its key) is retried once with cookies dropped, for both single videos and playlist metadata. Every file is passed through `_normalize_media_for_ios` — an ffmpeg step that guarantees H.264/AAC + `+faststart` so iOS can stream it. Output lands at `videos/{id}.mp4`.
4. YouTube downloads record the **channel**. `yt-dlp` prints it alongside the
   title (`%(channel,uploader|)s`), `download_video` stores it in
   `videos.channel`, and it rides in the `normalize` job's payload so the
   ffmpeg step can write it into the mp4 as `-metadata artist=` — the tag
   QuickTime and Finder read. Only that process may spawn ffmpeg, so the
   payload is the only way the tag can be written. The clients filter on the
   **column** (`serialize_video` exposes `channel`, the iOS search box matches
   it, `VideoRow` shows it under the title) — nothing reads the container tag.
   Rows downloaded before the column existed stay NULL until
   `POST /api/videos/backfill-channels`, which walks them with one
   `yt-dlp --skip-download` lookup each; it fills the DB only and never
   re-tags files already on disk. The **video id** rides the same payload and
   becomes `-metadata comment=` — mp4 has no atom meaning "where this came
   from" and `comment` is the free-text one every tool shows. It is
   deliberately *not* searchable: the id is already `videos.source_key`, and
   nobody types one into a filter. Only YouTube rows get it; a tweet id is not
   a YouTube id.
4b. **A YouTube upload that names no group is classified into one as soon as
   yt-dlp returns, before any ffmpeg step.** The row starts in the `inbox`
   group; once `_download_youtube_media` has the metadata, `download_video`
   writes title and channel onto the still-`downloading` row and calls
   `services.classify_download` on a worker thread, which moves the row.
   Normalize comes after. Showing
   the video in its group fast is the priority: it used to be filed only once
   the whole conversion had finished, which
   kept a new video out of its group. The **badge**
   still waits for the file — `_announce_new_video` runs when the row turns
   `done` — so a group can list a video that is not badged or playable yet.
   The move writes `db.set_video_group` directly rather than
   `services.set_group`: the latter queues an SD rendition, and there is no
   mp4 to render at that point (`sd.enqueue_if_selected` runs after `done`).
   `classify_download` asks
   `classifier.classify` (SubQ's `subq-snap-preview`
   model, `SUBQ_API_KEY`; on any SubQ failure — HTTP/network error, malformed
   answer, a choice that isn't a group — it retries once on TypeSafe's `jev`,
   `JEV_API_KEY`, which speaks the same request; a low-confidence answer is
   not a failure and is not retried) to pick a group from title, channel, duration and
   the first 1500 chars of the description — yt-dlp prints the last two as
   `TW2WL_DURATION` / `TW2WL_DESC` (`%(description)j`, JSON, because the
   parser is line-based). The router passes `classify=True` only when
   `group_id` was omitted, so an explicit group — even the inbox — is never
   second-guessed; a video moved by hand during the download is left alone.
   Confidence below `CLASSIFY_MIN_CONFIDENCE` (0.6), no key, or both APIs
   failing leaves it in the inbox: classification can never fail a download,
   and the video is announced either way.
   Options are the group `name`s described by `groups.description` (falling
   back to the `label`; inbox excluded). Set it with `PATCH /api/groups/{id}`
   `{"description": "..."}` — null or blank clears it. Labels alone are too
   terse to separate look-alike groups (a 15-video trial put every "dormir"
   song in "children" at 0.98 confidence), so accuracy is a matter of writing
   good descriptions, not of tuning the threshold. Twitter and file uploads
   are not classified (no title or description to read).
5. Status transitions queued → downloading → done. **Failures don't get an `error` status** — `db.update_video(status="error")` and the download exception handler both *delete the row* instead. Don't rely on error rows existing.
5b. **Deleting a video mid-download stops the work, then leaves nothing behind.** Every
   stage polls "is the row still there" (`cancel.py`, 1s): yt-dlp's whole process
   group is killed (it runs its own ffmpeg), the pybalt task is cancelled (it
   downloads into its own temp dir, removed wholesale), and converter.py kills a
   running `normalize`/`sd` ffmpeg and records the job `failed` / `cancelled: video
   deleted`. `db.delete_video` drops the video's *queued* jobs. Whatever already
   reached `videos/` is removed by whichever side notices second: the endpoint
   deletes `{id}.mp4` even before the row has a filename, and the downloader's
   final `update_video` returns False for a vanished row and unlinks what it just
   moved in. A new stage that writes a file must keep both halves.
6. `GET /videos/{id}/stream` serves the MP4 with HTTP Range support (206 partial content), hand-rolled in `_parse_byte_range` / `_iter_file_range`, gated by an asyncio semaphore (`VIDEO_STREAM_LIMIT`).

### ffmpeg runs in exactly one process

`converter.py` is the only process that spawns ffmpeg. Web workers never do —
an SD rendition and upload normalization
call `db.enqueue_job` and return immediately. The runner claims jobs
`FFMPEG_JOB_LIMIT` at a time (default 2, env-overridable) from the `jobs` table,
ordered by `priority` then `id`; `sd` renditions run at priority 200, behind interactive work.

`./serve` runs it in its own tmux pane under `until ... do sleep 1; done`,
which respawns it on a crash; a clean exit (SIGTERM) only comes from `./serve`
replacing the pane. Queue depth is visible in
`log/backend.log`:

    [job] +1 kind=sd id=812 priority=200 queued=3
    [job] -1 kind=sd id=812 status=done secs=41

`ffmpeg_progress.run_ffmpeg` is how `sd` jobs spawn
ffmpeg (the `normalize` job still shells out via `downloader.py`, and the
preview endpoints grab frames directly in the web worker).
It appends `-progress pipe:1 -nostats` when given a duration and a callback,
and writes a 0..1 fraction to `jobs.progress` (throttled to ≥1% or ≥2s). stderr
gets its own pipe drained on a thread — merging it into stdout would corrupt the
progress stream, and not draining it deadlocks a verbose failure.

Only this process may run ffmpeg — that is the invariant that makes the startup
orphan reset correct (nothing else can hold a `running` job) and the cap real.
Adding a fourth ffmpeg call site means adding a job kind, not a BackgroundTask.
This exists because 226 concurrent BackgroundTask conversions took the machine
down on 2026-07-31; see `docs/superpowers/specs/2026-07-31-ffmpeg-job-queue-design.md`.

**Dev caveat:** `--reload` restarts uvicorn but not the converter. Editing
`converter.py` needs a full `./serve` restart.

### `/sd` — the iPad 1 player

A first-gen iPad on iOS 5.1.1 decodes only H.264 ≤720p30 Main@3.1 and speaks
no modern TLS, so it gets its own page over plain HTTP on the LAN
(`http://<mac-ip>:3050/sd`; the IP must be in `ALLOWED_HOSTS`). It plays
`videos/{id}.sd.mp4`, a rendition written by converter job kind `sd`
(`sd.build_sd`, priority 200) and flagged by `videos.sd_ready`. Selecting a
group on `/sd` queues its missing renditions; downloads finishing into that
group queue theirs (`sd.enqueue_if_selected`). The selected group and the
shuffle (every video once per round, no stored order) live in the single-row
`sd_state` table, seeded once to the group named `children`.
`python sd_backfill.py <group-name>` queues a group at priority 50 (`--force`
clears `sd_ready` first to rebuild every rendition, not just missing ones). The page's
script is ES5 and swaps `src` on the one `<video>` element — iOS 5 only lets a
tapped element keep playing, so reloading the page between videos would need a
tap each time. Delete removes the `.sd.mp4` with the mp4.
Renditions encode their audio with `aac_at` when ffmpeg has it
(`sd.audio_encoder`): ffmpeg's native `aac` now and then writes a frame the
iPad 1 decodes as a loud crack (video 629, 6:12.4, recorded off the jack).
Job kind `sd_audio` (`sd.rebuild_sd_audio`, queued by `python sd_reaudio.py`)
swaps new audio into an existing rendition without touching its video, keeping
`sd_ready` and the old file unless the result matches it.
Spec: `docs/superpowers/specs/2026-09-18-sd-page-design.md`.

### Send to Yoto

The iOS video menu's "Send to Yoto de Elisa" calls
`POST /api/videos/{id}/yoto`, which POSTs `{path, title}` to
`YOSUBEE_LOCAL_URL`, yosubee (`~/c/yosubee`) on this same machine, with
`X-Local-Token: YOSUBEE_LOCAL_TOKEN`. Only the **path** crosses: yosubee
reads the mp4 off the shared disk and converts it to MP3 itself, so this adds
no ffmpeg call site here. The URL targets yosubee's Caddy port 3200, because
its Rails slots alternate between 3201 and 3202 across deploys. The query string
picks the yosubee user and the card (matched by title). It's fire and forget:
202 means yosubee queued it. The run then waits in yosubee's UI for an icon pick.
Unset URL -> 503.

### Layering — the SSR page and the JSON API share logic, don't duplicate it

- `db.py` — the only SQLite layer. Single `videos` table. `init_db()` is an **idempotent migration runner**: it does `CREATE TABLE IF NOT EXISTS`, then additive `ALTER TABLE` guards for each newer column, then backfills (`_backfill_positions`, `_backfill_youtube_preview_urls`) and cleanup. Schema changes go here as new idempotent guards, not a migrations framework.
- `services.py` — mutation logic (`set_group`, `classify_download`) called by **both** the HTML form endpoints and the JSON API endpoints in `main.py`. Put shared write logic here.
- `views/serializers.py` — `serialize_video` is the canonical video-to-dict presenter for the JSON API. Keep the API shape here.
- `views/render.py` + `views/templates/*.html` — the server-rendered HTML page.

**The PWA declares no `apple-touch-startup-image`, deliberately.** It used to
ship ~50 per-device splash PNGs selected by `(device-width) and (device-height)
and (-webkit-device-pixel-ratio) and (orientation)` media queries — the
canonical markup every generator emits — and iOS still got it wrong: on an iPad
Mini 6 in landscape it matched the *portrait* entry (744×1133) and stretched it
to 1133×744, squashing the logo. Safari neither swapped the device dimensions
nor evaluated `orientation` as landscape, so no arrangement of those queries
fixes it. With no startup image at all, iOS composes the splash itself from the
manifest's `background_color` (`#111111`) and 512px icon, correctly at every
size and orientation. Don't reintroduce the per-device list.

The `groups` table is the source of truth for video groups. The iOS app's root renders `GET /api/groups` and no longer hardcodes anything, so there is no list to keep in sync.

Adding a group is `POST /api/groups`. Deleting one is `DELETE /api/groups/{id}` (the card's `⋯` menu → Delete group): its videos are **moved into the inbox**, never deleted, and if `/sd` was playing it, `sd_state` falls back to no group. The inbox itself can't be deleted (409), and with no inbox at all every delete is refused, since there'd be nowhere to put the videos.

**Group order is saved whole, by `PUT /api/groups/order {"ids": [...]}`** (`db.set_group_order`, one transaction): unknown or repeated ids are a 400 that writes nothing, and a group missing from the list (created on another device meanwhile) goes after the listed ones. Positions become 0..n-1, so new groups still append. On iOS a card is long-pressed and dropped on another card to take its place, or on the New Group tile to go last. `GroupStore.reorder` applies the same rule locally and rewrites `position`, because the mirror is sorted by it. `GroupsView.move` sends quick drags one after another so an older order can't land last.

**Group covers can be generated pixel art (PixelLab).** `POST /api/icons/generate
{"prompt"}` calls PixelLab's Pixen model (`pixellab.py`, `PIXELLABS_API_TOKEN`,
the same call yosubee makes) and waits ~30-40s for a 64x64 PNG, saved as
`data/group_icons/<random hex>.png`. It is only a preview: nothing touches a
group until `PUT /api/groups/{id}/icon {"icon": name}` stores the name in
`groups.icon` (`null` clears it). `serialize_group` exposes it as `icon_url`
(`/group-icons/<name>.png`, unauthenticated, immutable). On iOS it wins over
the emoji (`PixelIconView`, nearest-neighbour, disk-cached by name), and the
emoji comes back when the icon is removed. 64px, not yosubee's 16: a Yoto
screen is 16x16, a group card isn't. Unused previews are never deleted (a few
KB each).

**Per-group display settings live on the group row, not in a client's
UserDefaults.** `groups.display_titles` (added by an idempotent `ALTER TABLE`
guard, default 0) overlays each video's title on its player in that group's
web view — white with a small black shadow — via a `.title-overlay` div in the
`card` macro (`pointer-events: none`, hidden while the video plays). The iOS
grid ignores it: `VideoCell` always shows the title under the poster. Only iOS
can *set* it, through the `⋯` menu's "Display titles" toggle, which PATCHes
`display_titles` **alone** — `APIClient.updateGroup` always sends `emoji`, so
reusing it here would clear the group's cover. `VideoGroup` decodes the field
with `decodeIfPresent ?? false` because `GroupStore`'s UserDefaults mirror holds
blobs written before it existed.

**Group cards show a new-video badge, and it is derived from a play counter.**
`videos.play_count` (idempotent `ALTER TABLE` guard, nullable) counts every
playback start, and **NULL is a third state that carries the logic**: it means
*not announced yet* — a download still running. `db.mark_announced` moves NULL to 0, and 0 is what a badge
is: announced and never played. `downloader._announce_new_video` does that when
a download or upload finishes, whether or not the video was classified (4b
above).
Announcing is `WHERE play_count IS NULL`, so it can never drag an
already-watched video back into a badge.

`POST /api/videos/{id}/played` (`db.record_play`) bumps the count on **every**
playback start — `AppModel.markPlayed` deliberately does not deduplicate, since
a count that ignores replays is not a play count. What is *not* a new play is a
handover of an already-playing item between the mini player and the full-screen
player, so `VideoPlayerView.finishSetup` takes `countsAsPlay: false` on the
adoption path and `AudioQueuePlayer.adopt` never counted at all. The endpoint's
`changed` is true only for the 0 -> 1 step, which is the only one that moves a
badge, and the app refetches `/api/groups` on it instead of editing the count
locally.

`GET /api/groups` derives its per-group count from the column, so it never
drifts and a **move never adds to it** — a never-played video carries its badge
to the new group. The wire name is still `unread_count` (and
`VideoGroup.unreadCount`), frozen from when this was a boolean `unread` column,
which the migration folds in: `unread = 1` becomes 0 plays, any other finished
video becomes 1, anything unfinished stays NULL, and the old column is dropped.
That is what left every counter at zero on rollout.

### Auth

Write endpoints call `_check_token`: `Authorization: Bearer <UPLOAD_TOKEN>` compared with `secrets.compare_digest`. If `UPLOAD_TOKEN` is unset the server returns 503 (upload disabled). The SSR endpoint `/videos/{id}/group` is **not** token-gated, matching the old behavior.

**The web page authenticates with a cookie, the iOS app with a Bearer header.**
`POST /login` (a single form field) sets an HttpOnly `upload_token` cookie
holding the raw `UPLOAD_TOKEN`; `GET /` and `/videos` 303 to `/login?next=…`
without it, and `GET /logout` clears it. `_check_token_or_query` accepts the
cookie alongside Bearer and `?token=`, so nothing in the rendered HTML carries
a token in its URL any more — but Caddy serves downloaded MP4s
off disk and runs the same check itself, so `@ptunauth` in
`~/c/server/Caddyfile` carries the matching `not header Cookie
*upload_token={env.UPLOAD_TOKEN}*` line. **Changing `UPLOAD_TOKEN` to include
characters outside `[A-Za-z0-9._~-]` makes Starlette quote the cookie value and
that Caddy matcher stops matching.** Write endpoints stay Bearer-only, and the
page still gets its own token from the server-rendered `window.UPLOAD_TOKEN` —
this gates access to the page, it does not hide the token from someone already
logged in.

### iOS

- `ios/PatataTubeKit/` — a local SwiftPM package holding all logic (`APIClient`, `CacheManager`, `VideoStore`, `Video`, `CredentialStore`). This is the testable core; build/isolate bugs here with `swift build`.
- `ios/PatataTube/` — the SwiftUI app shell (`Sources/*.swift`), an XcodeGen target. `Video` decodes the server's snake_case JSON; `CacheManager` downloads MP4s into the shared `MediaStore` for offline playback; `VideoStore` does optimistic group/upload against `APIClient`.
- **The app talks to the LAN server when it can, the remote URL otherwise.**
  `AppModel.credentials` is a `RoutedCredentialStore` (PatataTubeKit,
  `ServerRoute.swift`) wrapping the Keychain store: its `baseURL` returns the
  Settings "Home URL" (default `http://192.168.1.1:3050`, blank turns it off)
  while `ServerPicker` has it marked reachable, and the configured remote URL
  otherwise. Everything that builds a server URL (APIClient, StreamProxy,
  image and stream URLs) reads `baseURL` live, so that one getter is the whole
  switch. The picker probes `GET /check-auth` with the token (1s, must be 200,
  so another network's 192.168.1.1 never counts) at launch, on every
  `NWPathMonitor` change and on foreground. `APIClient.send` falls back on its
  own: a LAN request that fails to connect flips the route to remote and is
  resent once through it (a POST only on a pure connect failure, never after a
  timeout, since it may have reached the server), and the picker re-probes 5s
  later. **Per-server state keys on `identityURL`, not `baseURL`** — it stays
  the remote URL on either route, or resume positions would look like they
  belonged to another server (`APIError.serverChanged`) every time the route
  flipped. Streams already in flight (AVPlayer, downloads) are not migrated
  when the route changes; the next request picks up the new base.
- **Navigation is one stack.** `RootTabView` renders a single `VideoGridView`
  with its own `NavigationStack` and the audio mini player docked under it;
  there is no tab bar (the TV and Movies tabs were removed with Plex on
  2026-11-20). `VideoStore.feed` is the single source of what's loaded. `Feed`
  is all videos or a group ID, for both API queries and persisted per-feed
  state. The root is `GroupsView`, which renders the server-owned group list. Its `GroupStore`
  is the single UserDefaults mirror of that list, covering both groups and
  their emoji so the offline-first screen renders before any fetch. Tapping a
  card pushes `Route.group(id:)`, and the `path` change selects that group feed,
  so a hand tap and a restored path take the same code path.
- **Download-all is bounded on the client too.** `withBoundedTaskGroup`
  (PatataTubeKit) runs at most `CacheManager.maxConcurrentDownloads` operations
  at once. This is not the same bound as `DownloadConcurrencyGate`, which covers
  only the transfer. One task per video is what sent 226 concurrent calls at
  the server on 2026-07-31. New bulk actions go through the bounded window, not
  a bare `withTaskGroup`.
- **"Download automatically" is a per-group switch stored on the device, not
  on the group row** (`DeviceGroupFlags`, UserDefaults `autoDownloadGroups`),
  because a download spends that device's storage. It sits in the group's `⋯`
  menu next to Remember position. While the app is in the foreground and any
  group is marked, `AppModel.startAutoDownloadPolling` lists each marked group
  every 5s and queues the `done`, `.notCached` videos it hasn't seen; a
  bounded pump (`maxConcurrentDownloads`) starts them, each finish pulling the
  next, so a video added mid-batch doesn't wait for the batch. Polling starts
  on `.active` and when the switch turns on, and stops on leaving `.active`.
  Paused or running downloads aren't `.notCached`, so a hand pause sticks; a
  failed one isn't retried until the next activation. When the polled group
  is the feed on screen and its ids/statuses differ from the grid's, the poll
  calls `store.refresh()` so the new video appears without a pull.
- **"Auto play new videos"** is a second device-local flag (`DeviceGroupFlags`,
  `autoPlayNewGroups`) that only acts with Download automatically on (its
  toggle is disabled otherwise). A video found on a poll *after* the group's
  first listing of the session is new — the first listing is the backlog, so
  opening the app never starts an old video. Once its auto-download has 4 MB
  (`AutoDownload.readyToAutoPlay`), `AppModel.autoPlayRequest` is published and
  `VideoGridView.autoPlayNew` plays it like a tap (audio in list mode), only if
  that group is open and nothing is playing (player, audio, PiP, resume alert).
- **The group-detail list plays audio, not video.** In a pushed group
  (`currentGroupID != nil`) at list size (`GridDisplayMode.list`), tapping a row
  starts `AppModel.audio` (`AudioQueuePlayer`) instead of presenting
  `VideoPlayerView`: one `AVPlayer` with nothing displaying it, so only sound
  comes out. It lives on `AppModel` like `pip` because playback outlives the
  list — grid switch, back, tab change and backgrounding all keep it running;
  only pause, an exhausted queue, or a full-screen player starting stops it
  (`startPlayback` calls `audio.stop()` first). Autoplay and randomize read the
  same per-scope toggles as the video player, and both are read live — the
  mini-player bar's shuffle toggle flips the running queue's order through
  `QueueNavigator.setRandomize`, the same way `bindPlayToEnd` re-reads autoplay
  at fire time, because a value snapshotted in `start()` ignores a toggle the
  bar shows as on. **Audio never *reports* resume positions** — it starts at 0
  and never writes one; the only start position it accepts is the one the
  full-screen player hands back on dismiss (below). The row's thumbnail carries
  the transport (dimmed overlay, `play.fill`/`pause.fill`); a download in
  flight is still only visible in the row's menu. There is deliberately no way
  to reach video from list mode — "Play and sleep" is audio too — so watching
  means leaving list mode. Queue stepping is shared with the video player via
  `QueueNavigator` (PatataTubeKit) and source selection via `PlaybackSource`;
  both were extracted out of `VideoPlayerView` for exactly that reason, so a
  new playback fallback belongs in `PlaybackSource`, not in one of the callers.
- **A full-screen player opened from the mini player hands playback back when
  it closes.** The bar's thumbnail tap goes through `PiPSession.restoreFullScreen`
  (which stops the audio queue), so the resulting cover carries
  `returnsToAudio: true` — passed per presentation, never read off `PiPSession`
  at dismiss time, or a later grid tap would inherit an old audio tap's flag.
  **The player itself goes with it, still playing.**
  `AudioQueuePlayer.relinquishPlayer` drops the queue's observers, Now Playing
  and navigator without pausing the player or releasing the audio session, and
  `PiPSession.restoreAdoptedPlayer` carries it to the presentation, where
  `VideoPlayerView.setup` adopts it (`finishSetup`) instead of building a
  second player over the same item — so there is no fresh `AVPlayerItem`, no
  seek and no re-buffer on the way in either. The presentation site *reads*
  that property (its closure can run twice for one presentation; handing the
  view nil the second time would strand a playing player) and `setup`
  *consumes* it, exactly once. A handover nothing adopts is paused by the next
  restore, and a cover dismissed before `setup` ran takes it back through
  `takeAdoptedPlayer` and hands it to the bar. `RootTabView`'s
  `audio.stop()` on every restore request is then a no-op for this path —
  `stop()` releases the audio session only if the queue actually still had a
  player.
  On dismiss `VideoPlayerView` consults `shouldReturnToAudio`
  (PatataTubeKit) and hands **the running `AVPlayer` itself** to
  `AudioQueuePlayer.adopt` — not a rebuilt one. Rebuilding (fresh
  `AVPlayerItem`, audio session dropped and retaken, seek, re-buffer) was
  audible as a gap right where the sound should carry on, so the handback is an
  ownership transfer instead: the same queue snapshot, the index the player is
  on *now* (autoplay may have moved it), and the second and play/pause state
  for free because it is the same player. That makes the dismissal an
  exemption from teardown exactly like the PiP handoff — `onDisappear` skips
  the pause and the audio-session deactivation, and `PiPSession.releaseController`
  takes the player out of the departing `AVPlayerViewController` (the same
  detach backgrounding does through `attached`). `NowPlayingManager` *is*
  detached either way, since the audio queue attaches its own to the same
  player and two of them would both answer the shared `MPRemoteCommandCenter`.
  It deliberately does **not** hand back when PiP is taking the player (the
  float keeps playing) or when the item played to its end (`reachedEnd` — an
  autoplay-off self-dismiss, sleep, or a dry queue), which would otherwise
  restart a finished track in the bar. `AudioQueuePlayer.start` stays the
  from-scratch path (a list tap) and still always starts at 0.
- **AirPlay gets its own source, because the receiver fetches the URL itself.**
  External playback (mirroring, or an Apple TV picked in a route picker) hands
  the Apple TV the item's URL. The stream proxy's `127.0.0.1` is the Apple TV
  itself there, and AirPlay doesn't forward the Bearer header — the TV shows a
  crossed-out icon. So `PlaybackSource.configureExternalPlayback` allows
  external playback only for a local file or `airplay_mp4`: the server's MP4
  `stream` URL with `?token=` (`AppModel.airPlayStreamURL`), chosen by the
  full-screen player when `PlaybackSource.airPlayRouteActive`. It is the MP4 `stream` URL, the only source there is. A route change mid-video swaps the item in place
  (`VideoPlayerView.switchSourceForAirPlay`). Every other item stays on the
  device and mirroring shows it; the audio queue never uses `airplay_mp4`.
- **The cache lives in another repository.** `MediaStore`, `StreamProxy`,
  `DownloadJobRunner` and `DownloadManager` are the package
  [`media-cache`](https://github.com/grillermo/media-cache) (`~/c/media-cache`),
  shared with Tele and pinned to an exact version in
  `ios/PatataTubeKit/Package.swift`. Fix cache bugs there, tag a new version,
  raise it here, and run `swift package resolve` in `ios/PatataTubeKit` and
  `ios/xtool`. **That repository is public.** PatataTubeKit's `CacheManager` is
  a thin layer over `DownloadManager`: video numbers to text keys (`MediaKey`),
  previews, posters and old releases' leftovers. `VideoRequests` builds the
  cache's requests and `DevLogMediaCacheLogger` sends its log to `DevLog`.
  Keys and file names are on people's phones: `StoredDownloadsUpgradeTests`.
- **Playback and downloads share one per-video store.** `MediaStore`
  (MediaCache) keeps one entry per cache key under
  `Documents/videos/.store/<key>/`: a sparse `data.bin` plus `entry.json`
  (ETag, size, committed ranges, pin/paused, last access), and in memory the
  **claims** — ranges a fetcher is downloading right now. Claims never
  overlap, so a byte is fetched once even while a video is watched and
  downloaded at the same time. `StreamProxy` answers AVPlayer's **full**
  requested range as one streamed 206 — never a capped window: 2.8 answered
  with 8 MB windows, and AVPlayer failed every longer file. It serves
  committed bytes from disk, waits for a fetcher at most 4 MB behind the
  playhead, or starts its own playback fetcher, which parks 32 MB ahead of
  what was sent (its claim is then *idle*, and a download may take over the
  rest). A download pins the entry and keeps `streamCount` fetchers on the
  holes (`DownloadJobRunner`). Fetchers ask for 4 MB at a time, and seeking,
  closing or pausing lets the piece on its way finish (up to 10 s), so no byte
  is fetched twice. **pause** keeps the committed
  ranges and the gate permit, **resume** refills the holes, **cancel** unpins
  and deletes once no player response still reads the entry. Whatever closes
  the last hole — a download or watching — renames `data.bin` to
  `videos/<id>.mp4`, so a video watched to the end *is* a download. Unpinned
  partial entries are LRU-evicted under 50 GB; pinned ones and finished mp4s
  never. `videos/.finished/<key>.json` records each finished mp4 (ETag,
  downloaded or only watched). The package's `MediaCachePolicy` options are
  Tele's; PatataTube passes none. `DownloadManager` keeps only the synchronous UI mirror and sends store
  writes through one serial queue (`settleStoreWork()` waits for it). First
  launch of 2.9 deletes `Caches/stream`, segmented part files and `.resume`
  files, and turns 2.8 paused downloads into paused entries that restart
  from zero once (`LegacyCacheMigration`). Design:
  `docs/superpowers/specs/2026-11-21-streaming-mp4-proxy-design.md`.
- **2.9.0 removed HLS.** `PlaybackSource` has four branches: `local_mp4`,
  `airplay_mp4`, `proxy_mp4` and `direct_mp4`. On activation
  `AppModel.migrateLegacyHLSDownloads` deletes 2.8's offline HLS packages
  (`hls-<id>`, `.hls-tmp`) and paused HLS downloads, and re-downloads those
  videos as mp4. Pending ids live in `UserDefaults` (`legacyHLSRedownloads`)
  until each download finishes or fails for good.
- **The in-app web bridge has an address bar.** `WebBridgeView` opens on the
  last committed page (`WebHistoryStore.lastURL`, `UserDefaults` key
  `webBridgeHistory`, 200 entries) rather than a hardcoded URL. Typing
  fuzzy-searches that history — whitespace is a wildcard, tokens must match in
  order. Enter routes through `WebAddress.destination`: **typed addresses win
  over the top history match**, so text that resolves as a URL always navigates
  there, and history only decides for text that isn't an address on its own.
  Resolution fills in `https://` and refuses anything without a host. There is
  deliberately no search-engine fallback.
- **Resume positions live on the server.** `videos.resume_secs` is written by
  `POST /api/videos/{id}/position`; the iOS player reports every 10s and on
  pause/background/dismiss/advance via `PlaybackPositionReporter`, mirroring
  each write into `UserDefaults` (`ResumePositionStore`) so offline playback
  still resumes and failed writes flush later. The Resume/Play-from-start
  alert only appears past 60s (`ResumeDecision`), and only for videos whose
  **group** has `groups.remember_position`
  on — a per-group switch in the group's `⋯` menu, PATCHed alone like
  `display_titles`, and read through `GroupStore.remembersPosition`. It used to
  be a per-video toggle (`videos.remember_position`); the migration turned on
  every group that held a video with it on, then dropped that column. Position
  is recorded for every video either way, so the switch only decides whether it
  is offered. Reaching the last 30s stores 0, and auto-advance inside the
  player always starts the next item at 0.

### Distribution — `./deploy` ships over the air only

The `.ipa` is signed **ad hoc** against the paid Apple Developer team in
`ios/PatataTube/Config/Local.xcconfig` (gitignored; `PATATATUBE_BUNDLE_ID` and
`DEVELOPMENT_TEAM`, over the committed placeholders in
`Config/PatataTube.xcconfig`), which `scripts/deploy/ipa_builder.rb` reads for
both the archive and the export so the two can never disagree. The helpers live
in `scripts/deploy/` (tested with minitest), and `PATATATUBE_UPLOAD_BASE` comes
from `.env`. `xcodebuild
-exportArchive` emits the OTA `manifest.plist` itself (the `manifest` key in
`ExportOptions.plist`), so it always describes the binary being published.

`./deploy` refuses a dirty tree. It copies the `.ipa`, the icon
(`patatatube-icon.png`, from `AppIcon.appiconset/icon-1024.png`), the manifest
(`patatatube-manifest.plist`) and the install page (`patatatube-install.html`,
plus the legacy `3cf25ffc-…-Install_PatataTube.html` name for old bookmarks)
into `~/c/file_server/files` on the macmini, the directory files.chiq.me's
file_server serves (over SSH from any other machine; a local copy on the
macmini itself), then commits the version bump, tags
`patatatube-ota-vX.Y.Z` (releases up to 2.7.31 were `vX.Y.Z`) and pushes. **The
manifest and install page URLs are constant across releases** — that is what
makes a Home Screen bookmark a permanent update button, so don't version them.

There is no AltStore source and no GitHub Release any more, and nothing calls
`gh`. `ios/apps.json`, `ios/manifest.plist` and `docs/install.html` are left
from the old routes and no longer updated.

An ad-hoc profile embeds the UDIDs registered on the portal **at build time**, so
registering a device is only half the job — the app must be redeployed before
that device can install it. `PATATATUBE_UNSIGNED=1 ./deploy` only builds: it
writes `ios/build/PatataTube-X.Y.Z-unsigned.ipa` and publishes, commits and tags
nothing, since an unsigned `.ipa` cannot be installed over the air.

Builds made by `./deploy` carry `PatataTubeOTAManifestURL` in Info.plist (an
xcodebuild command-line setting; any other build leaves it empty). With it, the
app registers a dynamic **Install Latest** quick action at launch, which opens
the `itms-services://` link and exits 1.5 s later so iOS can replace the bundle.

**Build and deploy from the immunemac, not the macmini** (since 2026-11-21): the
macmini's Xcode 26.3 / Swift 6.2.4 crashes compiling PatataTubeKit in Release
(`MediaStore`'s manifest flush), while Xcode 27.x builds it.

Full setup and troubleshooting: `ios/install.md`.

### Posters

- `GET /videos/{id}/preview` serves posters for **download** rows that have no external thumbnail (Twitter, file uploads — only YouTube fills `preview_url`) by grabbing a frame `PREVIEW_FRAME_OFFSET` seconds into the mp4, cached in `data/previews/` as `dl<id>.*.jpg`; frame 0 is black in most clips, which is what left those rows posterless.
- Downloads carry no subtitles: `_normalize_media_for_ios` drops them (`-sn`). HLS packaging, the only path that ever delivered subtitles, was removed on 2026-11-21 (`docs/superpowers/plans/2026-11-21-remove-hls.md`).

Movies and TV are not PatataTube's job: they play on the Apple TV through Infuse over SMB from `/Volumes/Media/media`. The Plex-backed library feature was removed on 2026-11-20 (`docs/superpowers/plans/2026-11-20-remove-plex-movies-tv.md`).

## Conventions

- **Every httpx call passes `trust_env=False`.** With it on, httpx asks urllib
  for the system proxies, which on macOS means `_scproxy.get_proxies()` -> a
  synchronous SystemConfiguration/XPC round trip to `cfprefsd`. On the child
  side of gunicorn's fork that Mach port is invalid: the call hangs ~30s and
  then **segfaults the whole worker**, taking any in-flight BackgroundTask with
  it. That is how video 809 ended up unclassified, unannounced and with no HLS job
  on 2026-09-20 (`classifier.py` was the one call site missing the flag; see
  `~/Library/Logs/DiagnosticReports/Python-*.ips`). Same family of bug as the
  fork hazard `gunicorn_conf.py` documents.
- ffmpeg/ffprobe/yt-dlp binaries and behavior are all env-overridable (`FFMPEG_BIN`, `FFPROBE_BIN`, `YTDLP_BIN`, `YTDLP_BROWSER`, `YTDLP_FORMAT`). Downloader code should keep reading these rather than hardcoding paths.
- `ALLOWED_HOSTS` env drives `TrustedHostMiddleware`; the default includes the production hosts plus `testserver` (FastAPI TestClient's host).
- Tests reload `db` then `main` after setting `DB_PATH`/`UPLOAD_TOKEN` env vars (see the `client` fixture in `tests/test_api.py`) — because both modules read env at import time. Follow that pattern for new integration tests.
- **Storage layout**: `paths.py` holds `VIDEOS_DIR`, derived from `MEDIA_ROOT` (env, default `.` — repo-relative). Setting `MEDIA_ROOT` moves downloaded MP4s off the boot disk onto an external volume; `paths.ensure_media_root()` runs at both `main.py` and `converter.py` startup and raises loudly if that volume isn't mounted, rather than silently refilling the boot disk. `data/watch_later.sqlite` and `data/previews/` always stay local.
