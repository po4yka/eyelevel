"""Select training fixations for manual review without changing the coverage counts."""

import math
from collections import defaultdict

import numpy as np

from .files import Record
from .gaze_metrics import Key, Point, Sample


def review(samples: list[Sample], limit: float) -> tuple[list[Sample], Record]:
    if not math.isfinite(limit) or limit <= 0:
        raise ValueError("expected a positive finite iris deviation limit")
    groups: dict[tuple[str, str, Point, int], dict[Key, list[Point]]] = defaultdict(
        lambda: defaultdict(list)
    )
    for sample in samples:
        for side, point in enumerate(sample.eyes):
            if point is not None:
                groups[sample.key[0], sample.pose, sample.target, side][sample.key].append(point)
    rejected: dict[Key, dict[str, float]] = defaultdict(dict)
    compared: set[Key] = set()
    for (_, _, _, side), visits in groups.items():
        if len(visits) < 3:
            continue
        compared.update(visits)
        points = np.array([np.median(visit, axis=0) for visit in visits.values()])
        deviations = np.linalg.norm(points - np.median(points, axis=0), axis=1)
        for key, deviation in zip(visits, deviations, strict=True):
            if deviation > limit:
                rejected[key]["left" if side else "right"] = float(deviation)
    selected = [s for s in samples if s.key not in rejected]
    return selected, {
        "limit_uv": limit,
        "compared": len(compared),
        "retained_frames": len(selected),
        "retained_fixations": len({s.key for s in selected}),
        "manual_review": [
            {"session": session, "target_index": index, "deviation_uv": distances}
            for (session, index), distances in sorted(rejected.items())
        ],
    }
