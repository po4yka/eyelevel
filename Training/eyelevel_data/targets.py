"""Verify the recorder target log without inferring fixation compliance."""

import hashlib
from bisect import bisect_right
from dataclasses import dataclass, field
from pathlib import Path
from uuid import UUID

from .files import Record, child, integer, number, records
from .scenario import GRID, validate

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

    def active(self, host: float) -> int | None:
        i = bisect_right(self.times, host)
        return i // 2 if i % 2 and host < self.events[i]["hostSeconds"] else None

    def step(self, host: float) -> Record | None:
        index = self.active(host)
        plan = self.display.get("scenario")
        return plan["steps"][index] if plan and index is not None else None

    def fixation_index(self, host: float, settle: float, margin: float) -> int | None:
        index = self.active(host)
        if index is None:
            return None
        stop = self.events[2 * index + 1]
        if (
            stop["kind"] == "answered"
            and "captureCutoffSeconds" not in stop
            and stop["answer"] == stop["target"]["orientation"]
            and self.times[2 * index] + settle + margin <= host < stop["hostSeconds"] - margin
        ):
            return index
        return None

    def shown(self, host: float) -> Record | None:
        i = bisect_right(self.times, host)
        if not i % 2:
            return None
        plan = self.display.get("scenario")
        if plan and plan["steps"][i // 2]["task"] not in ("fixate", "open", "blink", "squint"):
            return None
        return self.events[i - 1]["target"]


def _symbol(header: Record) -> None:
    if "symbolStyle" in header and header["symbolStyle"] != "arrow-v1":
        raise ValueError("unknown fixation symbol")
    if number(header["symbolPoints"]) <= 0:
        raise ValueError("invalid display size")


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
    _symbol(header)
    for key in ("widthPoints", "widthPixels", "heightPixels"):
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


def _event(event: Record, previous: list[Record], plan: Record | None) -> None:
    t = _timing(event, previous)
    target = event["target"]
    if integer(target["index"]) != len(previous) // 2 or target["orientation"] not in _DIRECTIONS:
        raise ValueError("invalid target")
    seconds = _duration(target, plan)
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
        _finish(event, previous[-1], seconds)


def _duration(target: Record, plan: Record | None) -> int:
    if plan:
        index = target["index"]
        if index >= len(plan["steps"]) or target != plan["steps"][index]["target"]:
            raise ValueError("target differs from scenario")
        return plan["steps"][index]["seconds"]
    for key in ("x", "y"):
        if not any(abs(number(target[key]) - v) < 1e-12 for v in GRID):
            raise ValueError("target outside grid")
    return 0


def _finish(event: Record, start: Record, seconds: int) -> None:
    kind = event["kind"]
    if (
        event["target"] != start["target"]
        or event["hostSeconds"] < start["timing"]["presentedSeconds"]
    ):
        raise ValueError("invalid target interval")
    expired = event["hostSeconds"] >= start["timing"]["presentedSeconds"] + (seconds or 5)
    if kind in ("interrupted", "ended"):
        return
    if seconds:
        if kind != "completed" or not expired:
            raise ValueError("invalid timed step")
    elif kind != ("timeout" if expired else "answered"):
        raise ValueError("invalid target finish")


def _lines(path: Path):
    for raw, key, value in records(path, 131071):
        if key == "session" and "scenario" in value:
            validate(value["scenario"])
        elif len(raw) > 8191:
            raise ValueError("oversized target record")
        yield raw, key, value


def _overlap(events: list[Record], first: float, last: float, arrival: float) -> None:
    for index in range(0, len(events), 2):
        show, stop = events[index : index + 2]
        if "captureCutoffSeconds" in show or stop["hostSeconds"] < first:
            raise ValueError("target outside capture")
        if "captureCutoffSeconds" in stop:
            cutoff = number(stop["captureCutoffSeconds"])
            ended = stop["kind"] == "ended" and cutoff <= stop["hostSeconds"]
            uncovered = (
                stop["kind"] in ("answered", "interrupted")
                and stop["hostSeconds"] < cutoff
                and show["timing"]["presentedSeconds"] > last
            )
            if (
                index + 2 != len(events)
                or not (ended or uncovered)
                or max(last, arrival, show["hostSeconds"]) >= cutoff
            ):
                raise ValueError("invalid target cutoff")
        elif show["timing"]["presentedSeconds"] > last:
            raise ValueError("target outside capture")


def targets(folder: Path, end: Record, first: float, last: float, arrival: float) -> Targets | None:
    path = child(folder, "targets.jsonl")
    if end["targetsSHA256"] == "none":
        if path.exists():
            raise ValueError("unexpected target log")
        return None
    digest = hashlib.sha256()
    header = None
    events: list[Record] = []
    ended = False
    for raw, key, value in _lines(path):
        digest.update(raw)
        if ended:
            raise ValueError("extra target record")
        if key == "session" and header is None:
            _display(value, end["sessionID"])
            header = value
        elif key == "event" and header is not None:
            _event(value, events, header.get("scenario"))
            events.append(value)
        elif key == "end" and integer(value) == len(events) and not len(events) % 2:
            ended = True
        else:
            raise ValueError("invalid target log")
    if not ended or header is None or digest.hexdigest() != end["targetsSHA256"]:
        raise ValueError("invalid target checksum or missing end")
    _overlap(events, first, last, arrival)
    return Targets(header, events)
