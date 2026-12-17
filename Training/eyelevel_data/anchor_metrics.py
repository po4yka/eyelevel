"""Compare detector exports with independent source-pixel landmarks."""

from collections import Counter
from collections.abc import Iterable
from dataclasses import dataclass, field
from fractions import Fraction

import numpy as np

from .anchor_review import SIDES
from .core import Frame
from .files import Record
from .gaze_metrics import stats
from .irises import Eye
from .tracking import Track


@dataclass
class Measurements:
    states: Counter[str] = field(default_factory=Counter)
    anchors: list[float] = field(default_factory=list)
    relative: list[float] = field(default_factory=list)
    predicted: list[float] = field(default_factory=list)
    irises: list[float] = field(default_factory=list)
    false_visible: Counter[str] = field(default_factory=Counter)

    def append(self, ref: Record, track: Track, eye: Eye, side: int) -> None:
        state = ref["state"]
        self.states[state] += 1
        if state != "open" and eye.xy is not None:
            self.false_visible[state] += 1
        if state not in ("open", "closed"):
            return
        a, b, *iris = np.asarray(ref["points"])
        center = (a + b) / 2
        if track.measured is not None:
            error = float(np.linalg.norm(track.measured[side] - center))
            self.anchors.append(error)
            self.relative.append(error / float(np.linalg.norm(a - b)))
            if track.predicted is not None and track.phase not in ("acquired", "reacquired"):
                self.predicted.append(float(np.linalg.norm(track.predicted[side] - center)))
        if iris and eye.xy is not None:
            self.irises.append(float(np.linalg.norm(eye.xy - iris[0])))

    def report(self) -> Record:
        anchors = self.states["open"] + self.states["closed"]
        return {
            "references": dict(self.states),
            "anchor_eligible": anchors,
            "anchor_missing": anchors - len(self.anchors),
            "anchor_coverage": len(self.anchors) / anchors if anchors else None,
            "anchor_px": stats(np.array(self.anchors)),
            "anchor_eye_widths": stats(np.array(self.relative)),
            "prediction_frames": len(self.predicted),
            "prediction_px": stats(np.array(self.predicted)),
            "iris_missing": self.states["open"] - len(self.irises),
            "iris_px": stats(np.array(self.irises)),
            "visible_when_closed": self.false_visible["closed"],
            "visible_when_occluded": self.false_visible["occluded"],
        }


@dataclass
class Continuity:
    phases: Counter[str] = field(default_factory=Counter)
    losses: Counter[str] = field(default_factory=Counter)
    recovery: list[float] = field(default_factory=list)
    start: Fraction | None = None
    first: Fraction | None = None
    acquired_ms: float | None = None
    censored: int = 0

    def append(self, frame: Frame, track: Track) -> None:
        self.phases[track.phase] += 1
        if self.first is None:
            self.first = frame.time
        if frame.reset and self.start is not None:
            self.censored += 1
            self.start = None
        if track.measured is None:
            self.losses[str(track.reason)] += 1
            if self.start is None and self.acquired_ms is not None:
                self.start = frame.time
        elif self.acquired_ms is None:
            self.acquired_ms = float(frame.time - self.first) * 1000
        elif self.start is not None:
            self.recovery.append(float(frame.time - self.start) * 1000)
            self.start = None

    def report(self) -> Record:
        total = self.phases.total()
        if not total:
            raise ValueError("empty tracking run")
        return {
            "frames": total,
            "phases": dict(self.phases),
            "lost": dict(self.losses),
            "availability": 1 - self.losses.total() / total,
            "first_acquisition_ms": self.acquired_ms,
            "recoveries": len(self.recovery),
            "unresolved": self.censored + int(self.start is not None),
            "recovery_ms": stats(np.asarray(self.recovery)),
        }


def compare(rows: Iterable[tuple[Frame, Record | None]]) -> Record:
    metrics = [Measurements(), Measurements()]
    continuity = Continuity()
    reviewed = 0
    for frame, ref in rows:
        track = frame.labels["eye_tracking"]
        continuity.append(frame, track)
        if ref is not None:
            reviewed += 1
            for i, side in enumerate(SIDES):
                metrics[i].append(ref[side], track, frame.labels["iris_detection"][i], i)
    return {
        "reviewed": reviewed,
        "continuity": continuity.report(),
        **{side: metrics[i].report() for i, side in enumerate(SIDES)},
    }
