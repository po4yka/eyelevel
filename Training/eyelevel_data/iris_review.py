"""Read reviewed source centers and derive separate auxiliary training targets."""

import csv
from fractions import Fraction
from pathlib import Path

import numpy as np

from .core import Array
from .files import Record, number

SIDES = ("right", "left")
_HEADER = ["session", "frame", "seconds"] + [
    side + suffix for side in SIDES for suffix in ("_action", "_iris_x", "_iris_y")
]


def read_review(path: Path, session: str, pts: Array, scale: Fraction) -> dict[int, Record]:
    result: dict[int, Record] = {}
    with path.open(newline="") as src:
        reader = csv.reader(src, strict=True)
        if next(reader, []) != _HEADER:
            raise ValueError("invalid iris review header")
        for values in reader:
            row = dict(zip(_HEADER, values, strict=True))
            index = int(row["frame"])
            if row["session"] != session or not 0 <= index < len(pts) or index in result:
                raise ValueError("invalid iris review identity")
            if abs(number(float(row["seconds"])) - float(int(pts[index]) * scale)) > 1e-6:
                raise ValueError("iris review time mismatch")
            result[index] = row
    if not result:
        raise ValueError("empty iris review")
    return result


def _center(review: Record, side: str, matrix: Array) -> tuple[float, float] | None:
    action = review[side + "_action"]
    values = [review[side + "_iris_" + axis] for axis in "xy"]
    if action == "exclude" and values == ["", ""]:
        return None
    if action not in ("keep", "replace") or not all(values):
        raise ValueError("inconsistent iris review action")
    xy = np.array([number(float(v)) for v in values])
    try:
        x, y = np.linalg.solve(matrix[:, :2], xy - matrix[:, 2])
    except np.linalg.LinAlgError as exc:
        raise ValueError("singular iris review transform") from exc
    if not (0 <= x < 96 and 0 <= y < 64):
        raise ValueError("reviewed center outside patch")
    return (float(x) - 47.5) / 64, (float(y) - 31.5) / 64


def apply_review(row: Record, review: Record) -> None:
    """Keep original labels for analysis. Never infer direction from a reviewed center."""
    row["iris_review"] = review
    blocked = any(row[k] for k in ("blink_candidate", "blink_transition", "sustained_narrow"))
    for j, side in enumerate(SIDES):
        if review[side + "_action"] != "exclude" and not (row["face"] and row[side + "_valid"]):
            raise ValueError("reviewed center without a patch")
        uv = _center(review, side, row["patch_to_frame"][j])
        row[side + "_review_uv"] = None if blocked else uv
