"""Verify every selected frame and count complete causal windows."""

import argparse
import json
from collections import Counter
from collections.abc import Iterator
from datetime import date
from pathlib import Path

from . import Frame, auxiliary, recordings, windows
from .blinks import with_blinks
from .irises import with_irises
from .reliability import with_reliability
from .tracking import with_tracking

# The `--frames` output of a host check. The join fails when the host and this package disagree.
_JOINS = {
    "blinks": with_blinks,
    "irises": with_irises,
    "tracking": with_tracking,
    "reliability": with_reliability,
}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--auxiliary", type=Path)
    inputs.add_argument("--recordings", type=Path)
    parser.add_argument("--split", required=True)
    parser.add_argument("--day", type=date.fromisoformat)
    parser.add_argument("--session")
    parser.add_argument("--camera")
    parser.add_argument("--length", type=int, default=8)
    parser.add_argument("--stride", type=int, default=1)
    for name in _JOINS:
        parser.add_argument(f"--{name}", type=Path, help=f"host output of --check-{name} --frames")
    args = parser.parse_args()
    if args.tracking and args.reliability:
        parser.error("--reliability joins the tracking rows too: do not use it with --tracking")
    data = auxiliary(args.auxiliary) if args.auxiliary else recordings(args.recordings)
    counts: Counter[str] = Counter()

    def frames() -> Iterator[Frame]:
        for frame in data.frames(
            args.split, day=args.day, session=args.session, camera=args.camera
        ):
            counts["frames"] += 1
            counts["segments"] += int(frame.reset)
            counts["streams"] += int(frame.index == 0)
            counts["camera_candidates"] += int(frame.labels.get("camera_candidate", False))
            yield frame

    joined = frames()
    for name, join in _JOINS.items():
        if path := getattr(args, name):
            # One line per frame. The join reads them in step with the frames.
            joined = join(joined, path.read_text().splitlines())
    counts["windows"] = sum(1 for _ in windows(joined, args.length, args.stride))
    print(json.dumps(counts, sort_keys=True))


if __name__ == "__main__":
    main()
