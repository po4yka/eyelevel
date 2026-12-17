"""Prepare aligned auxiliary sequences without interpreting missing labels as zeros."""

from dataclasses import dataclass

import numpy as np

from .core import Array, Window


@dataclass(frozen=True, repr=False)
class EyeSequence:
    window: Window
    luma: Array
    valid: Array
    iris_uv: Array
    iris_valid: Array
    direction_known: Array
    blink: Array
    seconds: Array
    delta: Array


def prepare_eyes(window: Window) -> EyeSequence:
    """Scale codes to [0, 1]. Keep image orientation, transfer function and eye order."""
    if window.anchor.stream.split != "auxiliary_only" or len(window.anchor.planes) != 1:
        raise ValueError("expected auxiliary eye patches")
    rows = [f.labels for f in window.frames]
    sides = ("right", "left")
    valid = np.array([[r[s + "_valid"] for s in sides] for r in rows], dtype=bool)
    uv = np.array(
        [
            [
                (r[s + "_review_uv"] or (None, None))
                if "iris_review" in r
                else (r[s + "_iris_u"], r[s + "_iris_v"])
                for s in sides
            ]
            for r in rows
        ],
        dtype=np.float32,
    )
    return EyeSequence(
        window=window,
        luma=window.pixels().astype(np.float32) / np.float32(255),
        valid=valid,
        iris_uv=uv,
        iris_valid=np.isfinite(uv).all(axis=2),
        direction_known=np.array(
            [r["horizontal"] != "unknown" and "iris_review" not in r for r in rows]
        ),
        blink=np.array([r["blink_candidate"] for r in rows]),
        seconds=np.array([float(f.time - window.anchor.time) for f in window.frames]),
        delta=np.array([float(f.delta) if f.delta is not None else np.nan for f in window.frames]),
    )
