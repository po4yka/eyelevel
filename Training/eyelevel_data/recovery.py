"""Read a verified prefix of an interrupted recording. Never create a training session."""

import argparse
import hashlib
import json
from collections.abc import Iterator
from itertools import islice
from pathlib import Path
from uuid import UUID

from . import planes
from .core import Array
from .files import Record, child, document, integer, local, records
from .recorder import _Index


def _entries(folder: Path, point: Record):
    count = integer(point["frames"])
    drops = integer(point["dropped"])
    if count <= 0 or drops < 0 or point["targetsSHA256"] != "incomplete":
        raise ValueError("invalid recovery marker")
    return islice(records(child(folder, "index.jsonl")), count + drops)


def _verify(folder: Path, point: Record) -> None:
    size = integer(point["bytes"])
    if not 0 < size <= child(folder, "frames.bin").stat().st_size:
        raise ValueError("truncated recording data")
    state = _Index(size)
    digest = hashlib.sha256()
    for raw, key, entry in _entries(folder, point):
        state.append(key, entry)
        digest.update(raw)
    state.finish(point)
    session = str(UUID(point["sessionID"])).upper()
    digest.update(f"{session}\nincomplete\n".encode())
    if digest.hexdigest() != point["indexSHA256"]:
        raise ValueError("invalid recovery checksum")


def recover(marker: Path) -> Iterator[tuple[Record, tuple[Array, ...]]]:
    """Read unlabelled planes in order. Never modify the source or use a partial target log."""
    marker = local(marker)
    folder = marker.parent
    point = document(marker, 4096)
    _verify(folder, point)
    state = _Index(point["bytes"])
    with child(folder, "frames.bin").open("rb") as src:
        for _, key, entry in _entries(folder, point):
            state.append(key, entry)
            if key == "frame":
                yield entry, planes.decode(src, entry)
        state.finish(point)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("marker", type=Path, help="A prefix-<frame count>.json file under data/")
    args = parser.parse_args()
    try:
        count = sum(1 for _ in recover(args.marker))
    except (OSError, ValueError, TypeError, KeyError) as error:
        parser.exit(1, f"Cannot recover this prefix: {error}\n")
    print(json.dumps({"status": "incomplete", "verified_frames": count, "training": False}))


if __name__ == "__main__":
    main()
