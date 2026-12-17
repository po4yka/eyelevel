"""Read offline reliability observations without changing external reference labels."""

from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from typing import Any

import numpy as np

from .core import Array, Frame, Window
from .tracking import Track, joined_rows

_SCENE = {"darkScene", "brightScene", "flatScene"}
_FAULTS = _SCENE | {"trackingLoss", "invalidCrop", "invalidEye", "multipleFaces", "disagreement"}
_WARNINGS = {
    "gap",
    "acquiring",
    "recovery",
    "weakFlow",
    "offset",
    "drift",
    "keyframe",
    "noLandmarks",
    "asymmetric",
    "prolonged",
    "eyeUncertain",
    "blinkBaseline",
    "invalidCrop",
}
_BLINKS = {
    "unavailable",
    "acquiring",
    "open",
    "narrowing",
    "asymmetric",
    "closing",
    "closed",
    "reopening",
    "prolonged",
}


@dataclass(frozen=True, slots=True)
class Eye:
    iris: str
    iris_valid: bool
    faults: tuple[str, ...]
    warnings: tuple[str, ...]
    quality: float | None
    signal: tuple[float, ...] | None


@dataclass(frozen=True, slots=True)
class Reliability:
    verdict: str
    faults: tuple[str, ...]
    warnings: tuple[str, ...]
    blink: str
    right: Eye | None
    left: Eye | None
    coverage: float | None
    disagreement: float | None
    faces: int | None


@dataclass(frozen=True, slots=True)
class ReliabilitySequence:
    reliable: Array
    review: Array
    unreliable: Array
    iris_valid: Array
    observations: tuple[Reliability, ...]


def _issues(items: list[str], allowed: set[str]) -> tuple[str, ...]:
    if not isinstance(items, list) or not set(items) <= allowed or len(items) != len(set(items)):
        raise ValueError("invalid reliability issues")
    return tuple(items)


def _number(value: Any, limit: float = 1) -> float:
    if type(value) not in (int, float) or not 0 <= value <= limit:
        raise ValueError("invalid reliability measurement")
    return float(value)


def _eye(data: dict[str, Any]) -> Eye:
    faults = _issues(data["faults"], {"outside", "bright", "dark", "flat"})
    warnings = _issues(
        data["warnings"],
        {
            "blur",
            "exposureChange",
            "weakIris",
            "narrow",
            "missing",
            "lowSupport",
            "irisConflict",
            "clippedIris",
            "settlingIris",
        },
    )
    iris = data["iris"]
    if iris not in {"visible", "weak", "missing", "blink", "narrow"}:
        raise ValueError("invalid iris state")
    if "clippedIris" in warnings and iris != "visible":
        raise ValueError("invalid clipped iris")
    if "irisConflict" in warnings and iris != "visible":
        raise ValueError("invalid iris conflict")
    valid = iris == "visible" and not faults and not warnings
    if data["irisValid"] is not valid or ("quality" in data) != (iris == "visible"):
        raise ValueError("inconsistent iris state")
    signal = None
    if "signal" in data:
        s = data["signal"]
        signal = (
            _number(s["mean"], 255),
            _number(s["contrast"], 128),
            _number(s["detail"], 1020),
            _number(s["dark"]),
            _number(s["bright"]),
        )
    if (signal is None) != ("outside" in faults):
        raise ValueError("inconsistent eye region")
    quality = _number(data["quality"]) if iris == "visible" else None
    eye = Eye(iris, valid, faults, warnings, quality, signal)
    if signal is not None:
        _check_eye(eye, signal)
    return eye


def _check_eye(eye: Eye, signal: tuple[float, ...]) -> None:
    mean, contrast, detail, dark, bright = signal
    expected = {
        "dark": dark > 0.45 or mean < 16,
        "bright": bright > 0.45 or mean > 239,
        "flat": contrast < 5,
        "blur": detail < 1.4 or detail < 0.055 * contrast,
        "lowSupport": eye.quality is not None and eye.quality < 0.18,
        "narrow": eye.iris == "narrow",
        "weakIris": eye.iris == "weak",
        "missing": eye.iris == "missing",
    }
    issues = set(eye.faults + eye.warnings)
    if dark + bright > 1 or any((key in issues) != value for key, value in expected.items()):
        raise ValueError("inconsistent eye signal")


def _check_report(report: Reliability, track: Track) -> None:
    if report.right is None or report.left is None:
        return
    closed = report.blink in {"closing", "closed", "prolonged"}
    for eye in (report.right, report.left):
        if (eye.iris == "blink") != closed or (
            (report.disagreement is None or report.disagreement >= 0.12) and eye.iris != "missing"
        ):
            raise ValueError("inconsistent iris and lid states")
    visible = [e for e in (report.right, report.left) if e.iris == "visible"]
    conflicts = sum("irisConflict" in e.warnings for e in visible)
    if report.blink == "reopening":
        if conflicts != len(visible):
            raise ValueError("inconsistent reopening observation")
    elif conflicts and (len(visible) != 2 or conflicts != 2):
        raise ValueError("inconsistent binocular conflict")
    error = report.disagreement or 0
    expected = {
        "disagreement": error >= 0.12,
        "invalidCrop": (report.coverage or 0) < 0.95,
        "acquiring": track.phase in {"acquired", "reacquired"},
        "keyframe": track.phase == "keyframe",
        "offset": (track.offset or 0) > 7,
        "weakFlow": track.support is not None
        and (track.support < 7 or (track.quality or 0) < 0.36),
        "drift": (track.drift or 0) > 0.065 or 0.075 < error < 0.12,
        "blinkBaseline": report.blink in {"acquiring", "unavailable"},
        "asymmetric": report.blink == "asymmetric",
        "prolonged": report.blink == "prolonged",
    }
    issues = set(report.faults + report.warnings)
    if any((key in issues) != value for key, value in expected.items()):
        raise ValueError("inconsistent frame measurements")


def _parse(data: dict[str, Any], lost: bool) -> Reliability:
    faults = _issues(data["faults"], _FAULTS)
    warnings = _issues(data["warnings"], _WARNINGS)
    verdict = "unreliable" if faults else "review" if warnings else "reliable"
    blink = data["blink"]
    if data["verdict"] != verdict or blink not in _BLINKS or lost != ("trackingLoss" in faults):
        raise ValueError("inconsistent frame verdict")
    if not lost and _SCENE.intersection(faults):
        raise ValueError("invalid scene check")
    if lost or "invalidCrop" in faults:
        if set(data) != {"verdict", "faults", "warnings", "blink"} or blink != "unavailable":
            raise ValueError("measurements without a crop")
        return Reliability(verdict, faults, warnings, blink, None, None, None, None, None)
    right, left = _eye(data["right"]), _eye(data["left"])
    if bool(right.faults or left.faults) != ("invalidEye" in faults):
        raise ValueError("inconsistent eye faults")
    if bool(right.warnings or left.warnings) != ("eyeUncertain" in warnings):
        raise ValueError("inconsistent eye warnings")
    faces = data["faces"]
    if type(faces) is not int or faces < 0 or (faces > 1) != ("multipleFaces" in faults):
        raise ValueError("invalid face count")
    error = _number(data["disagreement"], 65536) if "disagreement" in data else None
    if (error is None) != ("noLandmarks" in warnings) or (error is not None and faces != 1):
        raise ValueError("invalid landmark comparison")
    return Reliability(
        verdict, faults, warnings, blink, right, left, _number(data["coverage"]), error, faces
    )


def with_reliability(frames: Iterable[Frame], rows: Iterable[str]) -> Iterator[Frame]:
    """Load complete --check-reliability --frames output. Keep every frame."""
    clean = 0
    recovering = False
    reopened = False
    for frame, row in joined_rows(frames, rows):
        if "reliability" in frame.labels:
            raise ValueError("duplicate reliability")
        try:
            report = _parse(row["reliability"], row["tracking"]["phase"] == "lost")
            _check_report(report, frame.labels["eye_tracking"])
        except (KeyError, TypeError) as exc:
            raise ValueError("invalid reliability row") from exc
        settling = reopened and not frame.track_reset and "gap" not in report.warnings
        for eye in (report.right, report.left):
            if eye and ("settlingIris" in eye.warnings) != (settling and eye.iris == "visible"):
                raise ValueError("inconsistent iris settling interval")
        reopened = report.blink == "reopening" and not report.faults
        if frame.starts_window or report.faults:
            recovering = True
            clean = 0
        recovery = False
        if recovering and not report.faults:
            clean = 0 if set(report.warnings) - {"recovery"} else clean + 1
            recovering = clean < 2
            recovery = clean == 1
        if ("recovery" in report.warnings) != recovery:
            raise ValueError("inconsistent recovery interval")
        yield replace(frame, labels={**frame.labels, "reliability": report})


def prepare_reliability(window: Window) -> ReliabilitySequence:
    """Return advisory masks. The local iris flag describes only the eye observation."""
    reports = tuple(frame.labels["reliability"] for frame in window.frames)
    states = np.array([r.verdict for r in reports])
    eyes = np.array([[e is not None and e.iris_valid for e in (r.right, r.left)] for r in reports])
    return ReliabilitySequence(
        states == "reliable", states == "review", states == "unreliable", eyes, reports
    )
