"""Select independent calibration and evaluation observations from verified target sessions."""

import argparse
import json
import math
from collections import Counter
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path

from .camera import screen_point
from .core import Dataset, Frame, Source
from .recorder import recordings


@dataclass(frozen=True, slots=True)
class Fixation:
    frame: Frame
    target_index: int
    x: float
    y: float
    camera_mm: tuple[float, float, float] | None = None


def _sessions(data: Dataset, split: str) -> tuple[Source, ...]:
    selected = tuple(s for s in data.sources if s.stream.split == split)
    if not selected:
        raise ValueError(f"missing {split} sessions")
    for source in selected:
        log = source.targets
        if not log or not log.display["captureTimestampsOnHostClock"]:
            raise ValueError("expected targets and a shared clock")
    return selected


def _check_profiles(sources: tuple[Source, ...]) -> None:
    def signature(s: Source):
        m = s.metadata or {}
        return tuple(
            m.get(k) for k in ("mode", "profile", "screenCornersMM", "position", "placement")
        )

    if any(signature(s) != signature(sources[0]) for s in sources):
        raise ValueError("camera mode, profile or display arrangement mismatch")
    if len({(s.metadata or {}).get("distanceMM") for s in sources}) > 1:
        raise ValueError("recorded distance mismatch between sessions")


def partition(data: Dataset) -> tuple[tuple[Source, ...], tuple[Source, ...]]:
    """Never fit on the evaluator, legacy candidates or the final test."""
    calibration = _sessions(data, "train")
    evaluation = _sessions(data, "evaluator")
    check_setup(calibration, evaluation)
    return calibration, evaluation


def check_setup(calibration: tuple[Source, ...], evaluation: tuple[Source, ...]) -> None:
    if {s.stream.day for s in calibration} & {s.stream.day for s in evaluation}:
        raise ValueError("shared recording day")
    if {s.stream.session for s in calibration} & {s.stream.session for s in evaluation}:
        raise ValueError("shared recording session")
    for group in (calibration, evaluation):
        if len({s.stream.camera for s in group}) != 1:
            raise ValueError("select one camera per catalog")
    if calibration[0].stream.camera != evaluation[0].stream.camera:
        raise ValueError("camera mismatch")
    _check_profiles(calibration + evaluation)
    keys = (
        "displayName",
        "widthPixels",
        "heightPixels",
        "widthPoints",
        "heightPoints",
        "topInsetPoints",
    )
    displays = {
        tuple(s.targets.display[k] for k in keys) for s in calibration + evaluation if s.targets
    }
    if len(displays) != 1:
        raise ValueError("display mismatch")


def fixations(source: Source, settle: float, margin: float = 0) -> Iterator[Fixation]:
    """Use camera PTS, only correct answers, and the requested settling interval."""
    log = source.targets
    if not log or not log.display["captureTimestampsOnHostClock"]:
        raise ValueError("expected synchronized targets")
    if not math.isfinite(settle) or settle < 0:
        raise ValueError("invalid settling time")
    if not math.isfinite(margin) or margin < 0:
        raise ValueError("invalid timing margin")
    corners = (source.metadata or {}).get("screenCornersMM")
    for frame in source.read():
        index = log.fixation_index(float(frame.time), settle, margin)
        if index is None:
            continue
        target = log.events[2 * index]["target"]
        position = None
        if corners:
            inset = log.display["topInsetPoints"] / log.display["heightPoints"]
            position = screen_point(corners, target["x"], inset + (1 - inset) * target["y"])
        yield Fixation(frame, target["index"], target["x"], target["y"], position)


def coverage(group: tuple[Source, ...], settle: float, margin: float = 0) -> dict[str, int]:
    positions = Counter((f.x, f.y) for source in group for f in fixations(source, settle, margin))
    if not positions:
        raise ValueError("no eligible fixation frames")
    return {"sessions": len(group), "frames": positions.total(), "positions": len(positions)}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("catalog", type=Path)
    parser.add_argument("--settle", type=float, required=True)
    parser.add_argument("--timing-margin-ms", type=float, default=0)
    args = parser.parse_args()
    calibration, evaluation = partition(recordings(args.catalog))
    print(
        json.dumps(
            {
                "calibration": coverage(calibration, args.settle, args.timing_margin_ms / 1000),
                "evaluation": coverage(evaluation, args.settle, args.timing_margin_ms / 1000),
            }
        )
    )


if __name__ == "__main__":
    main()
