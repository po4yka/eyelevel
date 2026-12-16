"""Attach causal eye tracking from the local player before window selection."""

from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from fractions import Fraction
from typing import Any

import numpy as np

from .core import Array, Frame, Window
from .files import detector_row


@dataclass(frozen=True, slots=True)
class Track:
    phase: str
    vision: bool
    reason: str | None = None
    predicted: Array | None = None
    measured: Array | None = None
    crop: Array | None = None
    offset: float | None = None
    quality: float | None = None
    support: int | None = None
    reference: int | None = None
    drift: float | None = None


@dataclass(frozen=True, slots=True)
class TrackingSequence:
    predicted: Array
    measured: Array
    crop: Array
    offset: Array
    quality: Array
    valid: Array
    tracks: tuple[Track, ...]


def _points(value: Any) -> Array:
    pair = np.asarray(value)
    if (
        pair.shape != (2, 2)
        or pair.dtype.kind not in "iuf"
        or not np.isfinite(pair).all()
        or not (0 <= pair[0, 0] < pair[1, 0])
        or pair.min() < 0
        or pair.max() > 65536
    ):
        raise ValueError("invalid eye pair")
    return pair.astype(np.float64)


def _number(value: Any, maximum: float) -> float:
    if type(value) not in {int, float} or not 0 <= value <= maximum:
        raise ValueError("invalid tracking measurement")
    return float(value)


def _reading(data: dict[str, Any], index: int, start: int) -> Track:
    phase = data["phase"]
    vision = data["vision"]
    if type(vision) is not bool:
        raise ValueError("invalid Vision flag")
    if phase == "lost":
        if set(data) != {"phase", "vision", "reason"} or data["reason"] not in {
            "missing",
            "ambiguous",
            "displaced",
            "drift",
            "weak",
            "outside",
            "offset",
        }:
            raise ValueError("invalid loss")
        return Track(phase, vision, data["reason"])
    if (
        phase not in {"acquired", "tracked", "keyframe", "corrected", "reacquired"}
        or "reason" in data
    ):
        raise ValueError("invalid tracking phase")
    crop = _points(data["crop"])
    if np.any(crop >= [256, 128]):
        raise ValueError("eye outside binocular crop")
    residual = np.linalg.norm(crop - [[68, 64], [188, 64]], axis=1).max()
    if abs(residual - _number(data["offset"], 16)) > 1e-5:
        raise ValueError("invalid tracking offset")
    track = Track(
        phase,
        vision,
        predicted=_points(data["predicted"]),
        measured=_points(data["measured"]),
        crop=crop,
        offset=_number(data["offset"], 16),
    )
    if phase in {"acquired", "reacquired"}:
        if (
            track.offset != 0
            or track.predicted is None
            or track.measured is None
            or not np.array_equal(track.predicted, track.measured)
        ):
            raise ValueError("invalid acquisition position")
        if not vision or {"quality", "support", "drift", "referenceIndex"} & data.keys():
            raise ValueError("invalid acquisition")
        return track
    return _motion(track, data, index, start)


def _motion(track: Track, data: dict[str, Any], index: int, start: int) -> Track:
    support = data["support"]
    if type(support) is not int or not 5 <= support <= 16 or index <= start:
        raise ValueError("invalid motion history")
    result = replace(track, quality=_number(data["quality"], 1), support=support)
    if track.phase == "corrected":
        ref = data["referenceIndex"]
        if (
            type(ref) is not int
            or not start <= ref == index - 2
            or _number(data["drift"], 1) >= 0.12
        ):
            raise ValueError("invalid drift reference")
        return replace(result, reference=ref, drift=_number(data["drift"], 1))
    if {"drift", "referenceIndex"} & data.keys():
        raise ValueError("unexpected drift reference")
    return result


def _parse(line: str, frame: Frame, start: int) -> tuple[Track, dict[str, Any]]:
    try:
        row = detector_row(line, "tracking")
        if (
            row["session"] != frame.stream.session
            or row["camera"] != frame.stream.camera
            or any(type(row[key]) is not int for key in ("index", "scale", "pts"))
            or row["index"] != frame.index
            or row["scale"] <= 0
            or Fraction(row["pts"], row["scale"]) != frame.time
        ):
            raise ValueError("tracking frame mismatch")
        return _reading(row["tracking"], frame.index, start), row
    except (KeyError, TypeError) as exc:
        raise ValueError("invalid tracking row") from exc


def with_tracking(frames: Iterable[Frame], rows: Iterable[str]) -> Iterator[Frame]:
    """Preserve invalid frames. Never carry a training window through loss or a new track."""
    for frame, _ in joined_rows(frames, rows):
        yield frame


def joined_rows(
    frames: Iterable[Frame], rows: Iterable[str]
) -> Iterator[tuple[Frame, dict[str, Any]]]:
    """Match each tracking row once before loading optional diagnostics."""
    previous = None
    start = 0
    pending = None
    for frame, line in zip(frames, rows, strict=True):
        if previous is None or previous.stream != frame.stream or frame.reset:
            start = frame.index
            pending = None
        elif frame.index != previous.index + 1 or frame.time <= previous.time:
            raise ValueError("nonconsecutive tracking input")
        if "eye_tracking" in frame.labels:
            raise ValueError("duplicate eye tracking")
        track, row = _parse(line, frame, start)
        reset = track.phase in {"lost", "acquired", "reacquired"}
        if reset:
            start = frame.index + int(track.phase == "lost")
            pending = None
        elif track.reference is not None:
            if track.reference != pending:
                raise ValueError("invalid tracking reference frame")
            pending = None
        if track.vision and not reset:
            pending = frame.index
        yield (
            replace(frame, labels={**frame.labels, "eye_tracking": track}, track_reset=reset),
            row,
        )
        previous = frame


def prepare_tracking(window: Window) -> TrackingSequence:
    """Return source and crop positions as time, right/left eye, x/y."""
    tracks = tuple(frame.labels["eye_tracking"] for frame in window.frames)

    def points(key: str) -> Array:
        output = np.full((len(tracks), 2, 2), np.nan, dtype=np.float32)
        for i, track in enumerate(tracks):
            if track.measured is not None:
                output[i] = getattr(track, key)
        return output

    return TrackingSequence(
        points("predicted"),
        points("measured"),
        points("crop"),
        np.array([t.offset for t in tracks], dtype=np.float32),
        np.array([t.quality for t in tracks], dtype=np.float32),
        np.array([t.measured is not None for t in tracks]),
        tracks,
    )
