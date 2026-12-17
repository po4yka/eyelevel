"""Verify the recorder target log without inferring fixation compliance."""

import hashlib
from bisect import bisect_right
from dataclasses import dataclass, field
from pathlib import Path
from uuid import UUID

from .files import Record, child, integer, number, records

_GRID = [
    0.5 + 0.45 * sign * abs(pos) ** 1.5
    for sign, pos in ((-1, 1), (-1, 0.5), (1, 0), (1, 0.5), (1, 1))
]
_DIRECTIONS = {"up", "down", "left", "right"}


@dataclass
class Targets:
    display: Record
    events: list[Record]
    times: list[float] = field(init=False)

    def __post_init__(self) -> None:
        self.times = [e["timing"]["presentedSeconds"] for e in self.events]

    def timing_report(self) -> Record:
        result = {"source": self.display["timingSource"], "transitions": len(self.events)}
        if self.events:
            delays = sorted(
                1000 * (t - e["timing"]["requestedSeconds"])
                for t, e in zip(self.times, self.events, strict=True)
            )
            result.update(
                request_p95_ms=delays[(95 * len(delays) - 1) // 100], request_max_ms=delays[-1]
            )
        return result

    def shown(self, host: float) -> Record | None:
        i = bisect_right(self.times, host)
        return self.events[i - 1]["target"] if i % 2 else None


def _display(header: Record, session: str) -> None:
    if str(UUID(header["sessionID"])).upper() != session:
        raise ValueError("wrong target session")
    if not isinstance(header["displayName"], str):
        raise ValueError("invalid display name")
    for key in ("widthMillimeters", "heightMillimeters"):
        number(header[key])
    for key in ("widthPixels", "heightPixels"):
        integer(header[key])
    if header.get("timingSource") != "metal-presented-time-v1":
        raise ValueError("expected confirmed display timestamps, record this session again")
    if header["captureTimestampsOnHostClock"] is not True:
        raise ValueError("camera and targets need a shared clock")
    for key in ("widthPoints", "widthPixels", "heightPixels", "symbolPoints"):
        if number(header[key]) <= 0:
            raise ValueError("invalid display size")
    if not 0 <= number(header["topInsetPoints"]) < number(header["heightPoints"]):
        raise ValueError("invalid display inset")


def _timing(event: Record, previous: list[Record]) -> float:
    t = number(event["hostSeconds"])
    timing = event.get("timing")
    if not isinstance(timing, dict):
        raise ValueError("missing target presentation")
    request = number(timing["requestedSeconds"])
    shown = number(timing["presentedSeconds"])
    received = number(timing["confirmedSeconds"])
    if not 0 <= t <= request <= shown <= received or shown <= 0 or received - request > 2:
        raise ValueError("invalid target presentation")
    if previous:
        last = previous[-1]["timing"]
        if request < last["confirmedSeconds"] or shown <= last["presentedSeconds"]:
            raise ValueError("overlapping display requests")
    return t


def _event(event: Record, previous: list[Record]) -> None:
    t = _timing(event, previous)
    target = event["target"]
    if integer(target["index"]) != len(previous) // 2 or target["orientation"] not in _DIRECTIONS:
        raise ValueError("invalid target")
    for key in ("x", "y"):
        if not any(abs(number(target[key]) - v) < 1e-12 for v in _GRID):
            raise ValueError("target outside grid")
    kind = event["kind"]
    if (kind == "answered") != ("answer" in event) or event.get("answer", "up") not in _DIRECTIONS:
        raise ValueError("invalid answer")
    if t < 0 or len(previous) >= 20000:
        raise ValueError("invalid target time or count")
    if len(previous) % 2 == 0:
        if kind != "shown" or (
            previous
            and (
                previous[-1]["kind"] == "ended"
                or t < previous[-1]["timing"]["presentedSeconds"] + 0.7
            )
        ):
            raise ValueError("invalid target start")
    else:
        _finish(event, previous[-1])


def _finish(event: Record, start: Record) -> None:
    kind = event["kind"]
    if (
        event["target"] != start["target"]
        or event["hostSeconds"] < start["timing"]["presentedSeconds"]
    ):
        raise ValueError("invalid target interval")
    expired = event["hostSeconds"] >= start["timing"]["presentedSeconds"] + 5
    if kind not in ("interrupted", "ended", "timeout" if expired else "answered"):
        raise ValueError("invalid target finish")


def targets(folder: Path, end: Record, first: float, last: float) -> Targets | None:
    path = child(folder, "targets.jsonl")
    if end["targetsSHA256"] == "none":
        if path.exists():
            raise ValueError("unexpected target log")
        return None
    digest = hashlib.sha256()
    header = None
    events: list[Record] = []
    ended = False
    for raw, key, value in records(path, 8191):
        digest.update(raw)
        if ended:
            raise ValueError("extra target record")
        if key == "session" and header is None:
            _display(value, end["sessionID"])
            header = value
        elif key == "event" and header is not None:
            _event(value, events)
            events.append(value)
        elif key == "end" and integer(value) == len(events) and not len(events) % 2:
            ended = True
        else:
            raise ValueError("invalid target log")
    if not ended or header is None or digest.hexdigest() != end["targetsSHA256"]:
        raise ValueError("invalid target checksum or missing end")
    if events and (
        events[1]["hostSeconds"] < first or events[-2]["timing"]["presentedSeconds"] > last
    ):
        raise ValueError("target outside capture")
    return Targets(header, events)
