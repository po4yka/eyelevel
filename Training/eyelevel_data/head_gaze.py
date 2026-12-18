"""Fit a fixed personal screen map with measured image geometry."""

from collections import defaultdict
from dataclasses import replace

import numpy as np

from .core import Array
from .files import Record, number
from .gaze_metrics import Key, Sample, calibrate

# Nose offset in eye spans, image center fractions, log eye span and roll in radians.
_FLOOR = np.array([0.015, 0.015, 0.02, 0.02, 0.04, 0.05])
_POSES = ("level", "left", "right", "up", "down")


def features(values: object) -> tuple[float, ...]:
    if not isinstance(values, list) or len(values) != 6:
        raise ValueError("invalid head geometry")
    return tuple(number(v) for v in values)


def limits(samples: list[Sample]) -> Record:
    groups: dict[Key, list[tuple[float, ...]]] = defaultdict(list)
    for sample in samples:
        if sample.head is not None and any(sample.eyes):
            groups[sample.key].append(sample.head)
    rows = [np.median(group, axis=0) for group in groups.values()]
    if not rows:
        raise ValueError(
            "No measured head geometry. Use the current host and repeat Head movement."
        )
    low, high = np.percentile(rows, [1, 99], axis=0)
    pad = np.maximum(_FLOOR * 2, (high - low) * 0.15)
    return {"low": (low - pad).tolist(), "high": (high + pad).tolist()}


type Bounds = tuple[tuple[float, ...], tuple[float, ...]]


def bounds(data: Record) -> Bounds:
    low, high = features(data["low"]), features(data["high"])
    if any(a >= b for a, b in zip(low, high, strict=True)):
        raise ValueError("invalid head range")
    return low, high


def inside(head: tuple[float, ...] | None, span: Bounds) -> bool:
    return head is not None and all(
        a <= v <= b for a, v, b in zip(span[0], head, span[1], strict=True)
    )


def restrict(samples: list[Sample], data: Record) -> list[Sample]:
    span = bounds(data)
    return [s if inside(s.head, span) else replace(s, eyes=(None, None)) for s in samples]


def fit(samples: list[Sample], side: int) -> tuple[Array, Array]:
    groups: dict[Key, list[tuple[float, ...]]] = defaultdict(list)
    labels = {}
    for s in samples:
        uv = s.eyes[side]
        if uv is not None and s.head:
            groups[s.key].append((*uv, *s.head))
            labels[s.key] = s
    rows = np.array([np.median(group, axis=0) for group in groups.values()])
    targets = np.array([s.target for s in labels.values()])
    poses = np.array([s.pose for s in labels.values()])
    check_poses(rows, targets, poses)
    return solve(rows, targets), calibrate([s for s in samples if s.pose == "level"], side)


def check_poses(rows: Array, targets: Array, poses: Array) -> None:
    centers = {}
    for pose in _POSES:
        mask = poses == pose
        if (
            mask.sum() < 3
            or np.linalg.matrix_rank(np.column_stack((targets[mask], np.ones(mask.sum())))) < 3
        ):
            raise ValueError(f"Repeat the {pose} block with visible fixations across both axes")
        centers[pose] = np.median(rows[mask, 2:4], axis=0)
    turns = np.array([centers["left"] - centers["right"], centers["up"] - centers["down"]])
    if np.linalg.svd(turns, compute_uv=False).min() < 0.02:
        raise ValueError("Head turns are too small or indistinguishable. Repeat both axes.")


def solve(rows: Array, targets: Array) -> Array:
    # Keep the iris and intercept terms unpenalized. Shrink poorly observed motion.
    center = np.median(rows[:, 2:], axis=0)
    scale = np.maximum(rows[:, 2:].std(axis=0), _FLOOR)
    design = np.column_stack((rows[:, :2], np.ones(len(rows)), (rows[:, 2:] - center) / scale))
    penalty = np.diag([0.0] * 3 + [0.5] * 6)
    weights, _, rank, _ = np.linalg.lstsq(
        np.vstack((design, penalty)), np.vstack((targets, np.zeros((9, 2)))), rcond=None
    )
    if rank != 9:
        raise ValueError("Iris measurements do not span both axes")
    weights[3:] /= scale[:, None]
    weights[2] -= center @ weights[3:]
    return weights
