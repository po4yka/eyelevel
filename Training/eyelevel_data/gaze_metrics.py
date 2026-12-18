"""Personal screen calibration and held-out screen direction errors."""

from collections import defaultdict
from dataclasses import dataclass
from typing import Any

import numpy as np

from .core import Array
from .files import Record

type Point = tuple[float, float]
type Key = tuple[str, int]


@dataclass(frozen=True)
class Geometry:
    width: float
    height: float
    distance: float
    x: float
    y: float
    ipd: float

    def __post_init__(self) -> None:
        values = [self.width, self.height, self.distance, self.ipd, self.x, self.y]
        if not np.isfinite(values).all() or min(values[:4]) <= 0:
            raise ValueError("invalid screen or eye geometry")

    def check_distance(self, metadata: Record | None) -> None:
        if (metadata or {}).get("distanceMM", self.distance) != self.distance:
            raise ValueError("geometry differs from recorded distance")

    def rays(self, points: Array, side: int) -> Array:
        # Screen coordinates increase right and down from the viewer's perspective.
        origin = [self.x + (0.5 - side) * self.ipd, self.y]
        xy = (points - 0.5) * [self.width, self.height] - origin
        vectors = np.column_stack((xy, np.full(len(xy), self.distance)))
        return vectors / np.linalg.norm(vectors, axis=1, keepdims=True)


@dataclass(frozen=True)
class Sample:
    key: Key
    target: Point
    eyes: tuple[Point | None, Point | None]
    pose: str = "unknown"
    head: tuple[float, ...] | None = None
    stabilized: tuple[Point | None, Point | None] | None = None


def _design(uv: Array) -> Array:
    return np.column_stack((uv, np.ones(len(uv))))


def calibrate(samples: list[Sample], side: int) -> Array:
    """Give each fixation one vote, regardless of response time."""
    groups: dict[Key, list[Point]] = defaultdict(list)
    targets = {}
    for sample in samples:
        point = sample.eyes[side]
        if point is not None:
            groups[sample.key].append(point)
            targets[sample.key] = sample.target
    if len(groups) < 3:
        raise ValueError("too few visible calibration fixations")
    design = _design(np.array([np.median(group, axis=0) for group in groups.values()]))
    screen = np.array(list(targets.values()))
    model, _, rank, _ = np.linalg.lstsq(design, screen, rcond=None)
    if rank < 3 or np.linalg.matrix_rank(_design(screen)) < 3:
        raise ValueError("calibration does not span both axes")
    return model


def angles(rays: Array) -> Array:
    x, y, z = rays.T
    return np.degrees(np.column_stack((np.arctan2(x, z), np.arctan2(y, np.hypot(x, z)))))


def _errors(expected: Array, actual: Array) -> Array:
    angle = np.arctan2(
        np.linalg.norm(np.cross(expected, actual), axis=1), np.sum(expected * actual, axis=1)
    )
    return np.column_stack((np.degrees(angle), abs(angles(actual) - angles(expected))))


def stats(values: Array) -> Record | None:
    if not len(values):
        return None
    median, p95 = np.percentile(values, [50, 95])
    return {"median": float(median), "p95": float(p95)}


def _jitter(keys: list[Key], angles: Array) -> Record:
    groups: dict[Key, list[Array]] = defaultdict(list)
    for key, angle in zip(keys, angles, strict=True):
        groups[key].append(angle)
    scatter = np.array([np.std(v, axis=0) for v in groups.values() if len(v) >= 2])
    return {
        "fixations": len(scatter),
        **{
            axis: stats(scatter[:, i]) if len(scatter) else None
            for i, axis in enumerate(("horizontal", "vertical"))
        },
    }


@dataclass(frozen=True)
class Screen:
    pixels: Point
    geometry: Geometry | None


def measure(samples: list[Sample], side: int, model: Array, screen: Screen) -> tuple[Record, Array]:
    valid = np.array([s.eyes[side] is not None for s in samples], dtype=bool)
    used = [s for s in samples if s.eyes[side] is not None]
    # Missing predictions remain in the denominator and have no numeric error.
    errors = np.full((len(samples), 4), np.nan)
    keys = [s.key for s in used]
    report: Record = {"frames": len(used), "fixations": len(set(keys))}
    report["coverage"] = len(used) / len(samples) if samples else None
    report["unverified"] = len(samples) - len(used)
    if used:
        design = _design(np.array([s.eyes[side] for s in used]))
        if len(model) == 9:
            design = np.column_stack((design, np.array([s.head for s in used])))
        prediction = design @ model
        target = np.array([s.target for s in used])
        delta = (prediction - target) * screen.pixels
        errors[valid, 0] = np.linalg.norm(delta, axis=1)
        report["bias_px"] = np.mean(delta, axis=0).tolist()
        report["jitter_px"] = _jitter(keys, prediction * screen.pixels)
        if screen.geometry:
            expected = screen.geometry.rays(target, side)
            actual = screen.geometry.rays(prediction, side)
            errors[valid, 1:] = _errors(expected, actual)
            report["jitter_deg"] = _jitter(keys, angles(actual))
            report["vertical_up_deg"] = stats(errors[valid, 3][expected[:, 1] < 0])
            report["vertical_down_deg"] = stats(errors[valid, 3][expected[:, 1] > 0])
    return report | summarize(errors), errors


def summarize(errors: Array) -> Record:
    names = ("screen_px", "direction_deg", "horizontal_deg", "vertical_deg")
    return {
        name: stats(column[np.isfinite(column)])
        for name, column in zip(names, errors.T, strict=True)
    }


def positions(test: list[Sample], errors: Array) -> list[Record]:
    groups: dict[Point, list[int]] = defaultdict(list)
    for index, sample in enumerate(test):
        groups[sample.target].append(index)
    result = []
    for target, indices in sorted(groups.items()):
        rows = errors[indices]
        result.append(
            {
                "target": target,
                "eligible": len(rows),
                "both_visible": int(np.isfinite(rows[:, 0]).sum()),
                "screen_px": stats(rows[np.isfinite(rows[:, 0]), 0]),
                "direction_deg": stats(rows[np.isfinite(rows[:, 1]), 1]),
            }
        )
    return result


def evaluate(train: list[Sample], test: list[Sample], screen: Screen) -> dict[str, Any]:
    if not test:
        raise ValueError("no eligible evaluation frames")
    if {s.key[0] for s in train} & {s.key[0] for s in test}:
        raise ValueError("shared recording session")
    result = score_models((calibrate(train, 0), calibrate(train, 1)), test, screen)
    if not result["right"]["frames"] and not result["left"]["frames"]:
        raise ValueError("no visible evaluation eyes")
    return result


def score_models(models: tuple[Array, Array], test: list[Sample], screen: Screen) -> Record:
    right, a = measure(test, 0, models[0], screen)
    left, b = measure(test, 1, models[1], screen)
    both = np.maximum(a, b)
    valid = np.isfinite(both[:, 0])
    return {
        "eligible_frames": len(test),
        "eligible_fixations": len({s.key for s in test}),
        "right": right,
        "left": left,
        "binocular": {
            "frames": int(valid.sum()),
            "coverage": float(valid.mean()) if len(test) else None,
            "unverified": len(test) - int(valid.sum()),
            **summarize(both),
            "positions": positions(test, both),
        },
    }
