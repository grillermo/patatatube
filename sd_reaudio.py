#!/usr/bin/env python3
"""Queue an audio-only rebuild (`sd_audio` job) of every ready SD rendition.

    python sd_reaudio.py             # queue them
    python sd_reaudio.py --dry-run   # only count them

Renditions encoded before the switch to aac_at can hold a native-aac frame
that cracks on the iPad 1. This keeps each rendition's video and re-encodes
its audio from the source download (sd.rebuild_sd_audio), about 130x real
time on the macmini. Safe to re-run: renditions with a finished `sd_audio`
job and jobs already pending are skipped. Only enqueues; converter.py does the
work, so restart it first if it predates the `sd_audio` kind.
See docs/superpowers/plans/2026-12-18-rebuild-sd-audio.md.
"""
import sys

from dotenv import load_dotenv

load_dotenv()

import db  # noqa: E402
import sd  # noqa: E402


def main(argv: list[str]) -> int:
    if argv[1:] not in ([], ["--dry-run"]):
        print("usage: python sd_reaudio.py [--dry-run]", file=sys.stderr)
        return 2
    db.init_db()
    ids = db.sd_reaudio_ids()
    if argv[1:] == ["--dry-run"]:
        print(f"{len(ids)} SD rendition(s) need new audio")
        return 0
    queued = already = 0
    for video_id in ids:
        if db.enqueue_job("sd_audio", video_id, priority=sd.SD_BACKFILL_PRIORITY) is None:
            already += 1
        else:
            queued += 1
    print(f"sd_audio: queued {queued}, already queued {already}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
