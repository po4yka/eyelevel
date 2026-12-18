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
from .camera import check_catalog, metadata_bytes, validate_metadata
from .core import Cadence, Dataset, Frame, Source, Stream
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
    first_pts: float = 0
    last_pts: float = 0
    last: float = 0
    time: Fraction | None = None
    initial: Record | None = None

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
        self.last_pts = float(t)
        if not self.count:
            self.first_pts = float(t)
            self.initial = entry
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
            if "camera" in entry:
                raise ValueError("unexpected metadata in end record")
            end = entry
            state.finish(end)
        else:
            state.append(key, entry)
            digest.update(raw)
    if end is None:
        raise ValueError("missing stream end")
    session = str(UUID(end["sessionID"])).upper()
    raw_camera = metadata_bytes(directory)
    digest.update(raw_camera)
    digest.update(f"{session}\n{end['targetsSHA256']}\n".encode())
    if digest.hexdigest() != end["indexSHA256"]:
        raise ValueError("invalid index checksum")
    end["sessionID"] = session
    log = targets(directory.parent, end, state.first_pts, state.last_pts, state.last)
    if raw_camera and state.initial:
        metadata = validate_metadata(raw_camera, end, state.initial)
        if log and (
            metadata["hostClock"] != log.display["captureTimestampsOnHostClock"]
            or (
                log.display.get("scenario")
                and len(log.display["scenario"]["steps"]) != metadata["plannedTargets"]
            )
            or len(log.events) > 2 * integer(metadata["plannedTargets"])
        ):
            raise ValueError("capture clock or plan mismatch")
        end["camera"] = metadata
    return end, log


@dataclass(frozen=True)
class _Recording:
    directory: Path
    end: Record
    log: Targets | None

    def _metadata(self, entry: Record, pts: Fraction) -> Record:
        if "camera" in self.end:
            entry["camera"] = self.end["camera"]
        if self.log:
            entry["display"] = {k: v for k, v in self.log.display.items() if k != "scenario"}
            if "scenario" in self.log.display:
                entry["scenario_step"] = self.log.step(float(pts))
            entry["shown_at_pts"] = self.log.shown(float(pts))
        return entry

    def read(self, stream: Stream) -> Iterator[Frame]:
        end, _ = _scan(self.directory)
        if self.end != end:
            raise ValueError("recording changed")
        previous = None
        layout = None
        cadence = Cadence()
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
                current = entry["pixelFormat"], data[0].shape, entry["effects"].copy()
                dt = None if previous is None else t - previous
                reset = cadence.gap(dt, bool(drops) or current != layout)
                yield Frame(
                    stream,
                    entry["index"],
                    t,
                    dt,
                    reset,
                    data,
                    self._metadata(entry, t),
                    tuple(drops),
                )
                previous, layout = t, current
                drops.clear()


def _streams(folder: Path) -> Iterator[tuple[Path, Record, Targets | None]]:
    # A display is a child of a camera stream, even if its directory was renamed.
    if (folder.parent / "index.jsonl").exists():
        raise ValueError("select the camera instead of its display stream")
    group = child(folder, "session.json")
    if not group.exists():
        if (folder.parent / "session.json").exists():
            raise ValueError("select the complete stream group")
        end, log = _scan(folder)
        # Only a single-camera writer binds camera.json to the stream checksum.
        if folder.name.casefold() == "display" and "camera" not in end:
            raise ValueError("cannot use a display stream as a camera")
        if folder.name in {"a", "b", "c"} and "camera" not in end:
            raise ValueError("select the complete stream group")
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


CATALOG_SPLITS = frozenset({"train", "validation", "test", "evaluator", "auxiliary_only"})


def recordings(catalog: Path) -> Dataset:
    """Read a JSON array with relative path, day, split and nominal fps for each session."""
    catalog = local(catalog)
    sources = []
    for item in document(catalog):
        folder = child(catalog.parent, item["path"])
        day = date.fromisoformat(item["day"])
        split = item["split"]
        fps = Fraction(str(item["fps"]))
        if fps <= 0 or split not in CATALOG_SPLITS:
            raise ValueError("invalid split or rate")
        for directory, end, log in _streams(folder):
            metadata = end.get("camera")
            camera = check_catalog(item, metadata) if metadata else directory.name
            intent = item.get("intent", "unknown")
            if log and (plan := log.display.get("scenario")):
                if plan["split"] != split or item.get("intent", plan["name"]) != plan["name"]:
                    raise ValueError("scenario does not match catalog")
                intent = plan["name"]
            stream = Stream(end["sessionID"], camera, day, split, intent)
            recording = _Recording(directory, end, log)
            sources.append(
                Source(
                    stream,
                    partial(recording.read, stream),
                    log,
                    directory,
                    end["dropped"],
                    metadata,
                )
            )
    return Dataset(sources)
