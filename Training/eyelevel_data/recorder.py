"""Load verified single streams and complete a/b/c recordings."""

import hashlib
from collections.abc import Iterator
from dataclasses import dataclass
from datetime import date
from fractions import Fraction
from functools import partial
from pathlib import Path
from uuid import UUID

from . import planes
from .core import Dataset, Frame, Source, Stream
from .files import Record, child, document, integer, local, number, records
from .targets import Targets, targets


def timestamp(entry: Record) -> Fraction:
    scale = integer(entry["presentationTimescale"])
    ticks = integer(entry["presentationValue"])
    if not 0 < scale < 2**31 or not -(2**63) <= ticks < 2**63:
        raise ValueError("invalid timestamp")
    return Fraction(ticks, scale)


@dataclass
class _Index:
    size: int
    offset: int = 0
    count: int = 0
    dropped: int = 0
    first: float = 0
    last: float = 0
    time: Fraction | None = None

    def append(self, key: str, entry: Record) -> None:
        t = timestamp(entry)
        if self.time is not None and t < self.time:
            raise ValueError("presentation time went backwards")
        self.time = t
        if key == "dropped" and isinstance(entry["reason"], str) and entry["reason"]:
            self.dropped += 1
            return
        if key != "frame" or integer(entry["index"]) != self.count:
            raise ValueError("invalid frame index")
        host = number(entry["hostSeconds"])
        if host < self.last:
            raise ValueError("invalid host time")
        self.last = host
        if not self.count:
            self.first = host
        self.offset = planes.validate(entry, self.offset, self.size)
        for name, kind in (("effects", bool), ("attachments", str)):
            data = entry[name]
            if not isinstance(data, dict) or any(not isinstance(v, kind) for v in data.values()):
                raise ValueError("invalid capture metadata")
        self.count += 1

    def finish(self, end: Record) -> None:
        expected = (self.count, self.dropped, self.size)
        if (
            not self.count
            or self.offset != self.size
            or expected != tuple(integer(end[k]) for k in ("frames", "dropped", "bytes"))
        ):
            raise ValueError("stream counts or size do not match")


def _scan(directory: Path) -> tuple[Record, Targets | None]:
    state = _Index(child(directory, "frames.bin").stat().st_size)
    digest = hashlib.sha256()
    end = None
    for raw, key, entry in records(child(directory, "index.jsonl")):
        if end is not None:
            raise ValueError("record after end")
        if key == "end":
            end = entry
            state.finish(end)
        else:
            state.append(key, entry)
            digest.update(raw)
    if end is None:
        raise ValueError("missing stream end")
    session = str(UUID(end["sessionID"])).upper()
    digest.update(f"{session}\n{end['targetsSHA256']}\n".encode())
    if digest.hexdigest() != end["indexSHA256"]:
        raise ValueError("invalid index checksum")
    end["sessionID"] = session
    return end, targets(directory.parent, end, state.first, state.last)


@dataclass(frozen=True)
class _Recording:
    directory: Path
    period: Fraction
    end: Record
    log: Targets | None

    def _metadata(self, entry: Record) -> Record:
        if self.log:
            entry["display"] = self.log.display
            entry["shown_at_callback"] = self.log.shown(entry["hostSeconds"])
        return entry

    def read(self, stream: Stream) -> Iterator[Frame]:
        end, _ = _scan(self.directory)
        if self.end != end:
            raise ValueError("recording changed")
        previous = None
        layout = None
        drops = []
        with child(self.directory, "frames.bin").open("rb") as src:
            for _, key, entry in records(child(self.directory, "index.jsonl")):
                if key == "end":
                    break
                t = timestamp(entry)
                if key == "dropped":
                    drops.append((t, entry["reason"]))
                    continue
                data = planes.decode(src, entry)
                current = entry["pixelFormat"], data[0].shape
                dt = None if previous is None else t - previous
                reset = (
                    bool(drops)
                    or current != layout
                    or dt is None
                    or not 0 < dt <= self.period * Fraction(8, 5)
                )
                yield Frame(
                    stream, entry["index"], t, dt, reset, data, self._metadata(entry), tuple(drops)
                )
                previous, layout = t, current
                drops.clear()


def _streams(folder: Path) -> Iterator[tuple[Path, Record, Targets | None]]:
    group = child(folder, "session.json")
    if not group.exists():
        if (folder.parent / "session.json").exists() or folder.name in {"a", "b", "c"}:
            raise ValueError("select the complete stream group")
        end, log = _scan(folder)
        yield folder, end, log
        return
    header = document(group, 16384)
    if len(header["streams"]) != 3:
        raise ValueError("invalid group size")
    hashes = set()
    for name, expected in zip(("a", "b", "c"), header["streams"], strict=True):
        directory = child(folder, name)
        end, log = _scan(directory)
        if end != expected or end["sessionID"] != header["sessionID"] or end["dropped"]:
            raise ValueError("inconsistent stream group")
        hashes.add(end["targetsSHA256"])
        yield directory, end, log
    if len(hashes) != 1:
        raise ValueError("inconsistent target logs")


def recordings(catalog: Path) -> Dataset:
    """Read a JSON array with relative path, day, split and nominal fps for each session."""
    catalog = local(catalog)
    sources = []
    for item in document(catalog):
        folder = child(catalog.parent, item["path"])
        day = date.fromisoformat(item["day"])
        split = item["split"]
        fps = Fraction(str(item["fps"]))
        if fps <= 0 or split not in {"train", "validation", "test", "evaluator", "auxiliary_only"}:
            raise ValueError("invalid split or rate")
        for directory, end, log in _streams(folder):
            stream = Stream(
                end["sessionID"], directory.name, day, split, item.get("intent", "unknown")
            )
            recording = _Recording(directory, 1 / fps, end, log)
            sources.append(Source(stream, partial(recording.read, stream), log))
    return Dataset(sources)
