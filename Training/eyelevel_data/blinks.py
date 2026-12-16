"""Join the host detector output to the original stream before making windows."""

import json
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from fractions import Fraction
from typing import Any

import numpy as np

from .core import Array, Frame, Window

_PHASES = {"open", "narrowing", "asymmetric", "closing", "closed", "reopening", "prolonged"}


@dataclass(frozen=True, slots=True)
class BlinkEvent:
    onset: int
    peak: int
    offset: int
    duration: float
    depth: float


@dataclass(frozen=True, slots=True)
class BlinkReading:
    source: str
    phase: str
    closure: tuple[float, float] | None
    event: BlinkEvent | None


@dataclass(frozen=True, slots=True)
class BlinkSequence:
    closure: Array
    valid: Array
    confirmed: Array
    readings: tuple[BlinkReading, ...]


def _number(value: Any, maximum: float = 1) -> float:
    if type(value) not in {float, int} or not 0 <= value <= maximum:
        raise ValueError("invalid blink value")
    return float(value)


def _integer(value: Any) -> int:
    if type(value) is not int:
        raise ValueError("expected integer in blink row")
    return value


def _event(data: dict[str, Any], earliest: int, index: int) -> BlinkEvent:
    onset, peak, offset = (_integer(data[key]) for key in ("onset", "peak", "offset"))
    duration = _number(data["duration"])
    if not earliest <= onset <= peak < offset == index or duration <= 0:
        raise ValueError("invalid blink interval")
    return BlinkEvent(onset, peak, offset, duration, _number(data["depth"]))


def _reading(row: dict[str, Any], frame: Frame, earliest: int) -> BlinkReading:
    scale = _integer(row["scale"])
    if (
        row["session"] != frame.stream.session
        or row["camera"] != frame.stream.camera
        or _integer(row["index"]) != frame.index
        or scale <= 0
        or Fraction(_integer(row["pts"]), scale) != frame.time
        or row["input"] not in {"Vision", "Stored openings"}
    ):
        raise ValueError("blink stream or timestamp mismatch")
    data = row["reading"]
    phase = data["phase"]
    closure = None
    event = None
    if phase in _PHASES:
        pair = data["closure"]
        closure = (_number(pair["right"]), _number(pair["left"]))
    elif phase not in {"acquiring", "unavailable"} or "closure" in data:
        raise ValueError("invalid blink phase")
    if "event" in data:
        if phase != "reopening":
            raise ValueError("unexpected blink event")
        event = _event(data["event"], earliest, frame.index)
    return BlinkReading(row["input"], phase, closure, event)


def with_blinks(frames: Iterable[Frame], rows: Iterable[str]) -> Iterator[Frame]:
    """Read one JSON line per frame. Preserve auxiliary labels and reset boundaries."""
    previous = None
    earliest = 0
    source = None
    for frame, line in zip(frames, rows, strict=True):
        if previous != frame.stream:
            source = None
            previous = frame.stream
        if frame.reset:
            earliest = frame.index + 1
        try:
            reading = _reading(json.loads(line), frame, earliest)
        except (KeyError, TypeError) as exc:
            raise ValueError("invalid blink row") from exc
        if source is not None and reading.source != source:
            raise ValueError("blink source changed within stream")
        if "blink_detection" in frame.labels:
            raise ValueError("duplicate blink detection")
        source = reading.source
        if reading.closure is None or reading.event is not None:
            earliest = frame.index + 1
        yield replace(frame, labels={**frame.labels, "blink_detection": reading})


def prepare_blinks(window: Window) -> BlinkSequence:
    """Return right and left closure. Only the confirmation frame carries an event."""
    readings = tuple(frame.labels["blink_detection"] for frame in window.frames)
    closure = np.full((len(readings), 2), np.nan, dtype=np.float32)
    confirmed = np.zeros(len(readings), dtype=np.bool_)
    for index, reading in enumerate(readings):
        if reading.closure is not None:
            closure[index] = reading.closure
        confirmed[index] = reading.event is not None
    return BlinkSequence(closure, np.isfinite(closure), confirmed, readings)
