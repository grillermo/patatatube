# Rebuild every /sd rendition's audio with aac_at

Status: **done 2026-12-18 (Plan A)**. Written the same day, after `7f5a67e`
switched new SD encodes to Apple's AAC encoder (`aac_at`). The `sd_audio` job
(`c718bc9`) rebuilt all 118 ready renditions in about 25 minutes (≈11 s each
off the external volume, slower than the 5 s measured from the internal disk),
none failed. Recorded off the iPad's jack, the rebuilt 629 played clean at 6:04
and 6:12.4 twice, while the old file still cracked at 6:12.4 in the same
session.

## Why

ffmpeg's native `aac` encoder now and then writes a frame that ffmpeg and macOS
decode cleanly but the iPad 1's decoder turns into a loud crack. In video 629
it is at 6:12.4 (plus a smaller one at 6:04). Recorded off the iPad's
headphone jack, it cracked on every play, and the same video with `aac_at`
audio played clean. Every rendition built before `7f5a67e` may have such
frames, and nothing short of playing it on an iPad 1 finds them, so all of
them get new audio.

## What there is to do (measured 2026-12-18)

- **115 SD files** on the macmini (`/Volumes/Media/patatatube/videos/*.sd.mp4`):
  21.6 h of video, 12.1 GB. Groups: children 60, asmr 49, brambly-hedge 5.
- **28 `sd` jobs pending** (26 queued, 2 running) in a converter that started
  before `7f5a67e`. They are being encoded with the native `aac` right now.
- Only the **audio** is wrong. The video stream (libx264 Main@3.1, 720p30) is
  what the iPad needs and stays as it is.

Two ways to rebuild, timed on the macmini against video 629 (10.9 min):

| Approach | Work per file | 629 took | Whole library |
|---|---|---|---|
| A. Audio only: copy the SD video stream, re-encode the source's audio with `aac_at` | demux + AAC encode | **5 s** (~130x real time) | **~15 min**, macmini alone |
| B. Full rebuild: `sd_backfill.py --force` (libx264 + `aac_at`) | full 720p encode | 120 s of video in 15 s (8x) | ~2.7 h with one ffmpeg; ~1.5 h with the converter's 2 |

**Recommendation: A, on the macmini alone.** Recruiting other machines doesn't
pay for this job. Moving 12 GB over the LAN (immunemac: ~12 MB/s on Wi-Fi)
takes longer than the macmini needs to do all of it, as
`distribute-compute/references/capabilities.md` already notes for audio-only
fixes. The distributed plan (B) is below for when the **video** has to be
re-encoded too, for example after a change to the SD video settings.

## Phase 0: stop producing bad files (both paths)

1. On the macmini, rerun `./serve`. The converter doesn't reload code, so this
   is what puts `7f5a67e` into effect for the 28 pending jobs.
2. Check: the next `[job] -1 kind=sd` file in `log/backend.log` has `aac_at`
   audio. `ffprobe` can't tell the two encoders apart by tags, so check from the
   converter process instead:
   `python_env/bin/python -c "import sd; print(sd.audio_encoder())"` prints `aac_at`.

Files finished before the restart (from today's backfill too) still need Phase A.

## Plan A: audio-only rebuild on the macmini (recommended)

ffmpeg may run only in the converter process (CLAUDE.md), so this is a **new
job kind**, not a script that spawns ffmpeg.

1. **`sd.reaudio_cmd(src, sd_file, dst)`**:
   `-i <sd.mp4> -i <source mp4> -map 0:v:0 -map 1:a:0? -c:v copy -c:a <audio_encoder()> -b:a 128k -ac 2 -movflags +faststart -f mp4 <part>`.
   Take the audio from the **source** mp4, not from the SD file, so it isn't
   another lossy generation. Test: argv shape, `-c:v copy`, encoder from
   `audio_encoder()`.
2. **`sd.build_sd_audio(video_id, …)`**, the handler body. It needs
   `sd_ready = 1`, the source file and the SD file. It writes `{id}.sd.mp4.part`
   and checks the result before swapping: same duration as the old SD file
   (±0.1 s), one video and one audio stream, AAC-LC stereo. Then `os.replace`
   over the SD file. **`sd_ready` stays 1 throughout**, so the old file plays
   until the instant it is replaced; on any failure the old file stays. Keep
   both halves of the deleted-mid-job rule: drop the part file, and unlink the
   output if the row vanished.
3. **Register `sd_audio`** in `converter.JOB_HANDLERS` (and next to the
   `kind == "sd"` cancellation branch at `converter.py:106`).
4. **Enqueue**: `python sd_backfill.py <group> --audio` (or a sibling script)
   queues one `sd_audio` job per `sd_ready` video at priority 50. The jobs
   table's unique pending index stops duplicates, and `done` `sd_audio` rows
   record which files have been redone, so a re-run skips them.
5. **Tests** (pytest; the converter tests already have a fake ffmpeg pattern):
   the swap happens only after the checks pass; a duration mismatch leaves the
   old file and `sd_ready = 1`; a row deleted mid-job leaves no file behind.
6. **Run**: `./serve` again (new handler), then queue children, asmr and
   brambly-hedge. Expect about 15 minutes. Watch
   `grep "kind=sd_audio" log/backend.log | tail`.
7. **Verify on the iPad**: the lab rig from this investigation (macmini
   `~/tmp-629/lab`, tmux `pt629lab`, iPad jack into the PC's mic input) plays
   the rebuilt `629.sd.mp4` from 5:57 and checks 6:04 and 6:12.4 for the
   residual burst. It was 0.28 peak before; the `aac_at` test file was clean.
   Then listen through a couple of others on the iPad.
8. **Clean up**: kill tmux `pt629lab` and `pt629dur` on the macmini, delete
   `~/tmp-629` (about 1.3 GB), and on the PC `/tmp/pt629*`. Optionally put the
   PC's capture gain back (`amixer -c 0 sset Capture 46`; it was +30 dB).

## Plan B: full re-encode spread across the machines (only if the video must change too)

Follows `~/c/agents-configs/skills/distribute-compute`. The macmini is the data
host: SSH can't read `/Volumes/*` there, so its helper runs inside tmux, in a
dedicated `sd-ops` session.

**Who does what.** `aac_at` exists only on the Apple Silicon Macs (checked
2026-12-18: macmini and immunemac have it; the PC's ffmpeg and macaliada's
static build don't). So workers encode **video only** (`-an`), and the macmini
adds the audio with `aac_at` during the swap. That is the 5 s step from Plan A,
so audio never depends on the worker's ffmpeg.

| Host | Encoder for the SD video | Expected | Takes items from |
|---|---|---|---|
| macmini | converter's `sd` jobs (libx264 veryfast, measured 8x) | ~half the library | top of the list |
| PC (RTX 4070) | `h264_nvenc -profile:v main -level 3.1 -rc vbr -cq 23 -maxrate 2.5M -bufsize 5M`, scale and `-r 30` as in `sd.encode_cmd` | fastest; benchmark first | bottom |
| immunemac | `h264_videotoolbox -profile:v main -level 3.1` with the same caps | ~10x | bottom, after the PC |
| macaliada | libx264 veryfast, same args as `sd.encode_cmd` | ~3.9x; only if the others leave a long tail | bottom |
| mactastic | none (throttled to 35%) | | |

Steps:

1. **Inventory and benchmark** (skill §1–2): copy one 2-minute source to each
   worker and time its encoder with the exact SD constraints. Check the
   iPad-critical output with ffprobe: `profile=Main`, `level=31`, ≤1280x720,
   30 fps, `yuv420p`. Play one benchmark output on the iPad 1 through the lab
   rig, because nvenc and VideoToolbox Main@3.1 streams have never been tested
   on it. Drop any encoder whose output the iPad refuses.
2. **Work list**: `select id from videos where sd_ready = 1 and status = 'done'`,
   longest first, so the long tail lands on fast machines.
3. **Claims**: one `.<id>.sd.converting` marker beside the SD file, created with
   noclobber; claims older than 12 h count as stale. Re-check `sd_ready` and that
   the row still exists right before each item. The macmini's own share runs as
   converter `sd` jobs, enqueued one at a time from the top, so it takes claims
   like everyone else.
4. **Worker loop**: fetch the source mp4 (staged by the macmini helper into
   `~/sd-xfer`), encode video only, push back.
5. **Swap on the macmini** (helper in tmux): mux the worker's video with the
   source audio encoded by `aac_at` into `{id}.sd.mp4.part`. Run the Plan A
   checks plus the profile and level checks, then `os.replace`, keep
   `sd_ready = 1` and release the claim. On a mismatch, keep the old file and
   release.
6. Long jobs run in their own tmux sessions; on a worker, `nohup` plus a
   `done` file, `caffeinate -is` on Macs.
7. **ETA and finish**: skill §5. Verify on the iPad as in Plan A step 7, then
   clean up `~/sd-xfer` on every host and the `sd-ops` session.
