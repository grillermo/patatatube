# PatataTube iOS — Manual Testing Guide

SwiftUI app, backend-driven video grid. Talks to PatataTube FastAPI server (repo root `main.py`).

## Features

### Video grid
- Backend-driven grid of video previews, populated from the JSON API
- Video title shown as an overlay on the preview (on a black background in each cell)
- Tab bar — Videos / TV / Movies. Videos opens on the server's group cards (initially Children, Adults, Anabel, ASMR); tapping one pushes that group's grid. TV and Movies load their Plex feeds directly.
- Selected tab and the open group persist across app launches
- Adjustable grid cell size via +/- zoom buttons (originally a pinch/spread gesture, since replaced)
- Pull-to-refresh
- Red error banner at the bottom when the server is unreachable

### Playback
- Tap a cell to open a fullscreen player that autoplays
- Autoplay is **on by default** for every feed/show scope on a fresh launch (nothing is persisted); the overflow menu and the in-player toggle (below the moon) turn it off
- Auto-dismisses on end of video in the foreground when autoplay is off; with autoplay on, a finished video advances to the next playable queue item (foreground or backgrounded); with autoplay off and backgrounded, playback pauses instead of dismissing
- Randomize toggle (overflow menu) — per feed, works with or without autoplay: "next" (Control Center) and autoplay-on-end pick from a shuffled order instead of the fixed list; the same video doesn't repeat back-to-back when the shuffle loops; toggling it off reverts that feed's "next" to sequential order the next time the player is opened (state remembered while the app stays open)
- Tap to dismiss
- Pull-down-to-dismiss gesture (the close "X" was removed in favor of gestures)

### Per-video actions
- Move a download to another group (the menu's Categorize submenu)
- Delete videos
- Download a single video for offline playback, with visual feedback on the download button

### Offline / caching
- Downloaded MP4s stream from a local cache (works with no network to the server)
- Configurable 1–4 simultaneous byte-range streams per video (default 2)
- The videos JSON API response is cached so the grid loads offline
- Video previews are cached too
- "Cache all videos" action in Settings downloads every visible video

### Upload
- Add a video by pasting a Twitter/X or YouTube URL; uploads from a group stay in that group, otherwise they go to the server's first group
- Requires a valid upload token (backend returns 401 otherwise)

### Settings & connection
- Configurable base URL and upload token
- "Test connection" to verify server reachability
- Optimistic UI: group moves reflect immediately, then reconcile with the server

### App shell
- App icon and launch splash generated from SVG

## Prereqs

- Xcode 26+ (tested w/ Xcode 26.3)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) — `brew install xcodegen`
- Backend server running (local or reachable host)

## 1. Start backend

From repo root:

```bash
./serve
```

Runs uvicorn on `http://0.0.0.0:3050` w/ reload.

Set upload token first (write endpoints require it):

```bash
cp .env.example .env
# edit .env, set UPLOAD_TOKEN=your-secret-token-here
```

## 2. Generate + open Xcode project

```bash
cd ios/PatataTube
xcodegen generate
open PatataTube.xcodeproj
```

(project.pbxproj is generated from `project.yml` — regenerate after pulling changes to that file.)

## 3. Run on simulator

Select scheme `PatataTube`, pick any iPhone simulator (18.0+ deployment target), hit Run (⌘R).

Sim → localhost networking: if server runs on your Mac, `http://localhost:3050` or `http://127.0.0.1:3050` reaches host machine directly from simulator (no extra config needed, unlike real device).

## 4. Configure app

On first launch grid is empty / errors — need server config:

1. Tap gear icon (top-left) → Settings
2. Base URL: `http://127.0.0.1:3050`
3. Upload token: same value as `UPLOAD_TOKEN` in `.env`
4. Tap Done

## 5. Manual test checklist

- [ ] Tab bar shows Videos / TV / Movies; Videos opens on the four group cards
      (Children, Adults, Anabel, ASMR) and ASMR is empty until something is
      moved into it.
- [ ] Long-press a group card and drop it on another: it takes that place and
      the order survives a relaunch and shows on the other device. Dropped on
      New Group it goes last. Tapping a card and its `⋯` menu still work. With
      the server unreachable the card goes back and "Couldn't save" appears.
- [ ] Tapping a group opens that group's grid; search only appears there, not on
      the group screen.
- [ ] Force-quit inside a group (and inside a show under TV) and relaunch: the
      app returns to that screen with its scroll position.
- [ ] A group never opened on this device shows a placeholder tile, not a
      spinner; after visiting it once (far enough for the first previewed video
      to render, which is what writes the preview disk cache the card reads),
      going back shows that video's preview on the card, and it survives
      relaunch with the network off.
- **Grid loads**: after saving settings, pull-to-refresh or relaunch → videos populate grid
- **Tab bar**: Videos / TV / Movies — tap one, its content loads; under Videos, tap a group card to load that group
- **Play video**: tap a cell → fullscreen player opens, autoplays, closes automatically on end-of-video; X button also dismisses
- **Move**: use a cell's menu → Categorize → pick another group and confirm the video leaves the current grid
- **Download/cache**: tap download on a cell → check cache state changes (icon/indicator); play same video again → should stream from local cache (test by killing network access to server and replaying)
- [ ] Set Streams per video to 4, download a large video, and confirm the
      server receives four disjoint byte ranges while the existing circular
      progress indicator advances to one cached MP4.
- [ ] Play the completed MP4 with network access disabled; verify playback and
      seeking across all former segment boundaries.
- [ ] Interrupt a four-stream download with Airplane Mode, restore the network,
      and verify completed segments are not requested again.
- [ ] Interrupt a download, terminate and relaunch the app, and verify the
      foreground resume completes using the original stream count.
- [ ] Change Streams per video while a download is interrupted; verify that
      download keeps its original ranges and the next new download uses the new
      count.
- [ ] Cancel a multiplexed download and immediately retry; verify progress
      starts at zero and no stale callback resets or corrupts the new attempt.
- [ ] Upgrade over an existing single-task `.resume` file and verify it
      completes as a legacy one-stream transfer.
- [ ] Cached video: tap the green checkmark → it turns into a red X; tap again → the local file is deleted and the button returns to the download arrow. Wait ~3s after arming without a second tap → it reverts to the green checkmark.
- **Cache all**: Settings → "Cache all videos" → downloads every visible video
- **Upload**: open a group, tap + (top-right) → paste video URL → Add → new video appears in that group after processing
- **Error banner**: point Base URL at unreachable host → red error banner appears at bottom of grid
- **Missing token**: clear upload token in Settings, try Add Video → upload should fail (401 from backend)
- Downloads tab: with several downloads running, the "In Progress" header shows
  an aggregate `MB/s` averaged over 5s; it stays non-negative as individual
  downloads finish, and disappears with the section when the queue empties.

### Stream cache / offline HLS

- [ ] Stream an HLS video partway, then tap Download — server access log shows only the *unstreamed* segments being fetched.
- [ ] Downloaded HLS video plays in airplane mode, with subtitle tracks available. (This is the offline-HLS cache route specifically — see the caveat under "Subtitle picker" below for the separate local-MP4 download route, which has no subtitle support at all.)
- [ ] Stream a Twitter/YouTube MP4 partway, then download — download completes and the file plays; progress starts ahead of 0% when part was streamed.
- [ ] Scrub backwards in a video you've been streaming — replay is instant (no network stall).
- [ ] Change a movie's audio language on the server, replay — new audio plays (stale segments not served).
- [ ] Delete a downloaded HLS video from Downloads — it disappears and re-streams fine.
- [ ] Kill the app mid-stream, relaunch, replay the same video — previously streamed parts don't refetch (check server log).

### Play-and-sleep
1. Grid: children's videos with status `done` show the dark bottom-right wedge with play+moon; adults/education/tv/movies cells and non-`done` children's rows do not.
2. Tap the wedge → video plays full screen. Tap elsewhere on the thumbnail → normal playback (autoplay behavior unchanged).
3. With autoplay ON, let a play-and-sleep video finish → screen goes black, no next video starts.
4. On the black screen: taps and swipes do nothing (no player controls, pull-down doesn't dismiss).
5. Press and hold ~2s anywhere on the black screen → returns to the grid.
6. (Device only) Leave the black screen untouched → device auto-locks after the system auto-lock interval.
7. Background the app before a play-and-sleep video ends; come back after it ends → the black screen is waiting.
8. Group list mode, "Play and sleep" from a row's menu (audio only) → at its end the whole app, tabs and mini player included, goes black; hold ~2s to clear it.
9. In-player moon toggle: start a normal video, tap it → moon button appears below the orientation-lock button, and the autoplay button below that. Tap it (turns accent) → the current video goes black at its end even with autoplay ON. Tap again to cancel. A video launched from the grid wedge shows the moon already on.

### Plex library

- [ ] Settings has valid base URL + token; tap the refresh (↻) toolbar button — spinner shows, then movie/TV items appear.
- [ ] "movies" tab shows the movie grid with Plex posters.
- [ ] "tv" tab shows one card per show with poster + episode count; tapping opens seasons → episodes with thumbs and summaries.
- [ ] Browse through movie and TV covers, return to the start, then relaunch the app; previously viewed covers appear without a loader even when their videos were never downloaded.
- [ ] Open a TV show: the episode list has an accessible top-right Download all
      control; a fully cached show leaves it disabled.
- [ ] Tap Download all with cached, active, and uncached episodes: only that
      show's uncached episodes start, in season/episode order, one at a time;
      the toolbar shows a disabled spinner and each row shows live progress.
- [ ] Cancel one active episode or let one fail: the toolbar batch continues to
      the next eligible episode; navigating back also leaves the started batch
      running.
- [ ] Playing an unprepared mkv episode leaves navigation responsive, replaces
  that episode's download button with a spinner, ignores a second Play tap for
  the same episode, then opens playback after conversion.
- [ ] Playing an already-compatible mp4 movie starts without any conversion wait.
- [ ] Download an unprepared episode: its download button first shows the
  buffering-style spinner, then the existing 44×44 determinate progress ring
  and green checkmark; airplane-mode playback works from cache.
- [ ] Delete on a library video removes it from the list; the original file on /Volumes/Media is untouched; a later refresh does not resurrect it.
- [ ] A conversion failure (e.g. unplug the Media volume mid-convert) shows an error and the episode can be retried.
- [ ] Movies tab shows portrait 2:3 poster cards (no letterbox bars); other tabs unchanged.
- [ ] Tap a movie card poster → detail page with poster, title, summary.
- [ ] Play from a movie detail page works for an unconverted library movie
  while the matching download button shows a spinner and no blocking overlay
  appears.
- [ ] Start one download from each surface (VideoCell, MovieDetailView, and an
      episode row): every visible matching control tracks live progress and
      finishes as a green checkmark.
- [ ] Tap each active progress ring: only the matching download is cancelled,
      its control immediately returns to the arrow, and no playback begins.
- [ ] After a network interruption, restore connectivity and tap Download:
      progress resumes through CacheManager rather than restarting.
- [ ] Cancel and immediately retry the same item: the new attempt continues to
      show progress and an old cancellation completion never resets it.
- [ ] Switch version or audio language during an attempt: the control resets to
      the newly selected identity; switching back rediscovers the old identity's
      live or completed cache state.
- [ ] Delete a cached movie from MovieDetailView: the green checkmark changes to
      the download arrow immediately, without waiting for a poll.
- [ ] Movie detail ellipsis menu still offers its cache action.

### Audio language selector (library movies)
- [ ] Open a MULTI movie's detail page: an "Audio" picker appears next to the
      Version picker, listing English/Spanish with source title tags.
- [ ] Single-audio movies show no Audio picker.
- [ ] Pick a language already in the converted file: play starts on that
      language immediately (no conversion).
- [ ] Pick a language missing from an old (pre-feature) conversion: status
      flips to "converting"; when done, playback uses the new language and the
      cached copy re-downloads.
- [ ] Cache a movie, go offline: cached playback still honors the picker
      choice (tracks are embedded in the MP4).
- [ ] While streaming (HLS), switching language repackages: next play carries
      the new language.

### Subtitle picker (sidecar subtitles)
- [ ] Open a movie with sidecar subs in MovieDetailView: a "Subtitles" picker
      appears next to Version/Audio, listing "Off" plus one entry per track,
      pre-selected to the server-flagged default without persisting a choice.
- [ ] Episode rows in EpisodesView show the same picker as a compact
      captions-bubble icon menu; episodes with no subtitle tracks show none.
- [ ] Pick a track, then play: subtitles appear in the chosen language; pick
      Off: captions are explicitly deselected instead of AVKit auto-selecting;
      leave untouched: AVKit auto-selects per its own default/system prefs.
- [ ] Background/foreground the app mid-playback: the subtitle selection and
      resume position are both still correct on return.
- [ ] Downloaded/offline playback via the local-MP4 cache route (`local_mp4`
      in `VideoPlayerView`) has zero subtitle support — no `.legible` media
      selection group at all on that route. This is an existing architectural
      constraint, not a bug; only the offline-HLS cache route (see "Stream
      cache / offline HLS" above) carries subtitles offline.

### Background audio
- [ ] Play a video, lock the phone → audio continues; lock screen shows title, artwork, and controls
- [ ] Play/pause and scrub from the lock screen and Control Center
- [ ] Switch apps mid-playback → audio continues
- [ ] Pause a video, then lock the phone or switch apps → playback remains paused
- [ ] Return to the app → video resumes in sync with audio
- [ ] Autoplay on, video ends while locked or backgrounded → playback advances to the next playable queue item; playback stops when no playable item remains
- [ ] Autoplay off, video ends while locked or backgrounded → audio stops at the end; returning to the app shows the paused end frame
- [ ] Pull-down-to-dismiss still works; AVKit tap/scrub controls still work
- [ ] AirPlay still works (full video on the external screen)

### Lock-screen next/previous + auto-advance

1. Play a video from the grid, lock the phone → lock-screen **next** starts the
   next video's audio; the title updates on the lock screen.
2. Lock-screen **previous** within the first 3 s → prior video; after 3 s →
   restarts the current one. On the first video it restarts.
3. On the last video, **next** stops playback (button greyed out).
4. Locked with autoplay on: a video ending auto-advances to the next one.
5. Foreground with autoplay off: a video ending dismisses the player.
6. With a feed or search active, the queue respects it.
7. Unplayable rows (unconverted library items) are skipped when advancing.

### Autoplay toggle

1. The switch sits in the toolbar of both the grid and a show's episode list;
   flipping it in one place shows it flipped in the other.
2. Autoplay on, play an episode from a show → it ends → the next episode in list
   order starts automatically.
3. Autoplay on, play the last episode → it ends → the player dismisses.
4. Autoplay off, an episode ends in the foreground → the player dismisses.
5. Relaunch the app → the switch is back to off (it is session-only by design).
6. Lock-screen next/previous keep working with the switch in either position.

## Notes

- `PatataTubeTests` covers the shared download button's state, rendering,
  interaction, polling, and task cancellation. Run it from `ios/PatataTube`
  with `xcodebuild test -project PatataTube.xcodeproj -scheme PatataTube
  -destination 'platform=iOS Simulator,name=iPhone 16e,OS=26.3.1'`.
- `PatataTubeKit` (Sources/PatataTubeKit) is a local SwiftPM package with the networking/cache/model logic — build it standalone with `swift build` inside `ios/PatataTubeKit` if isolating a bug there. The playback and download cache is a separate package, https://github.com/grillermo/media-cache.

### Player orientation lock

1. Start a normal video in portrait, tap the video, and confirm the upper-right unlocked-rotation button appears with the AVKit controls and hides after about four seconds.
2. Reveal the controls, enable the lock, rotate through both landscape directions, and confirm the player remains portrait.
3. Disable the lock while physically landscape and confirm the player immediately rotates to that landscape direction.
4. Repeat from landscape, including portrait upside down on iPad; confirm iPhone never enters portrait upside down.
5. Enable the lock with autoplay on and let the next video start; confirm the lock remains enabled.
6. Dismiss and open another video; confirm the lock starts disabled and normal rotation works.
7. Repeat in play-and-sleep playback; after the black completion overlay appears, confirm the orientation button cannot be revealed or tapped.
8. Enable Control Center Rotation Lock and confirm PatataTube's button reports only its own state; unlocking PatataTube does not disable the system setting.
9. Confirm scrubbing, native playback controls, pull-down dismissal, subtitles/audio selection, and AirPlay still work.

- **Player dismissal does not resurrect the player.** Open a show, play an
  episode, pull down to dismiss. The player must stay dismissed, and a single
  tap on the nav-bar back button must return to the shows list. (Regression
  test for the restoration task re-entry loop, 2026-08-02.)

## Releasing over the air (`./deploy`)

`./deploy` (Ruby, repo root; helpers in `scripts/deploy/`) builds an ad-hoc
signed `.ipa`, publishes it on files.chiq.me and tags the release. No App
Store, TestFlight or cable. Full Apple-side setup: `install.md`.

### One-time setup

- `ios/PatataTube/Config/Local.xcconfig` (gitignored; it overrides the committed
  `Config/PatataTube.xcconfig`, whose placeholder bundle ID keeps a fresh clone
  building):

  ```
  PATATATUBE_BUNDLE_ID = com.patatatube.app
  DEVELOPMENT_TEAM = <team id>
  ```

- In the repo `.env` (gitignored, shared with the backend):
  `PATATATUBE_UPLOAD_BASE=https://files.chiq.me`, and optionally
  `PATATATUBE_PUBLISH_DIR` if file_server's `files/` is not at
  `../file_server/files`. `./deploy` never overrides an exported variable.
- Register the App ID and every device on developer.apple.com, and sign in to
  Xcode → Settings → Accounts.

### Usage

```bash
./deploy                       # patch bump
./deploy minor|major|X.Y.Z
./deploy --yes                 # no confirmation prompt
./deploy --summary "Headline" --note "One bullet" --note "Another"
./deploy --devlog              # diagnostics build (see below)
```

Environment: `PATATATUBE_UNSIGNED=1` builds `ios/build/PatataTube-X.Y.Z-unsigned.ipa`
and publishes nothing; `PATATATUBE_TEAM_ID` overrides the team for one run;
`PATATATUBE_DEVLOG_URL` / `PATATATUBE_DEVLOG_PORT` move the DevLog server.

### What a run does

1. Preflight: on `main`, clean tree, `patatatube-ota-vX.Y.Z` (and legacy
   `vX.Y.Z`) tag unused, publish directory present, signing config present,
   codesign able to sign (it unlocks the login keychain if needed).
2. Bumps `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.yml`;
   any failure before the commit puts them back.
3. Archives and exports with `release-testing`; xcodebuild writes the OTA
   manifest itself.
4. Copies into file_server's directory: `PatataTube-X.Y.Z.ipa`,
   `patatatube-icon.png`, `patatatube-manifest.plist`,
   `patatatube-install.html`, and the same page under its old
   `3cf25ffc-…-Install_PatataTube.html` name.
5. Commits `Release PatataTube OTA patatatube-ota-vX.Y.Z`, tags it, pushes to
   `github`.

### Installing

Open https://files.chiq.me/files/patatatube-install.html in Safari, tap
Install, and add the page to the Home Screen: it always installs the newest
release. Builds made by `./deploy` also offer **Install Latest** when you touch
and hold the app icon.

### Diagnostics (`--devlog`)

A `--devlog` build sends DevLog records to `scripts/devlog/server.py` on this
Mac (port 19485), which writes `log/devlog.jsonl` and stores uploads in
`log/screens/`. Start it before installing the build:

```bash
scripts/devlog/server.py &
curl http://$(scutil --get LocalHostName).local:19485/api/devlog/health
```
