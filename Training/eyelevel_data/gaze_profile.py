"""Freeze the two affine maps before the operator selects evaluation recordings."""

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np

from . import gaze
from .core import Array, Source
from .files import Record, child, document, local, number
from .gaze_metrics import Sample, calibrate

type Models = tuple[Array, Array]


def validate_fit(fit: Source, instrument: bool) -> None:
    if not fit.metadata or fit.metadata["synthetic"]:
        raise ValueError("expected independent physical recording metadata")
    if instrument:
        if (
            fit.stream.split != "evaluator"
            or not fit.targets
            or fit.targets.display.get("scenario", {}).get("name") != "fine"
        ):
            raise ValueError("fit the instrument on a dedicated fine evaluator session")
    elif fit.stream.split != "train" or fit.stream.intent not in ("pilot", "grid", "unknown"):
        raise ValueError("expected fixed-head training fixations")


def timing(args: argparse.Namespace) -> None:
    if not 0 <= args.settle < 5 or not 0 <= args.timing_margin_ms < (5 - args.settle) * 500:
        raise ValueError("invalid fixation timing")


def binding(fit: Source, args: argparse.Namespace) -> Record:
    if not fit.directory:
        raise ValueError("missing calibration recording")
    with child(fit.directory, "index.jsonl").open("rb") as index:
        fingerprint = hashlib.file_digest(index, "sha256").hexdigest()
    return {
        "version": 1,
        "session": fit.stream.session,
        "camera": fit.stream.camera,
        "day": fit.stream.day.isoformat(),
        "instrument": args.instrument,
        "settle": args.settle,
        "timing_margin_ms": args.timing_margin_ms,
        "index_sha256": fingerprint,
    }


def digest(data: Record) -> str:
    encoded = json.dumps(data, sort_keys=True, separators=(",", ":"), allow_nan=False)
    return hashlib.sha256(encoded.encode()).hexdigest()


def eye(samples: list[Sample], side: int) -> Record:
    visible = [s for s in samples if s.eyes[side] is not None]
    try:
        matrix = calibrate(samples, side)
    except ValueError as exc:
        name = "Right" if side == 0 else "Left"
        raise ValueError(f"{name} eye: {exc}. Repeat the grid with both eyes visible.") from exc
    return {
        "matrix": matrix.tolist(),
        "frames": len(visible),
        "fixations": len({s.key for s in visible}),
        "positions": len({s.target for s in visible}),
    }


def create(fit: Source, args: argparse.Namespace) -> Record:
    validate_fit(fit, args.instrument)
    timing(args)
    identity = binding(fit, args)
    layout = []
    samples, coverage = gaze.analyze(fit, args, layout)
    profile = {
        **identity,
        "coverage": coverage,
        "right": eye(samples, 0),
        "left": eye(samples, 1),
        "layout": layout[0],
    }
    return {**profile, "sha256": digest(profile)}


def matrix(data: Record) -> Array:
    values = data["matrix"]
    if (
        not isinstance(values, list)
        or len(values) != 3
        or any(not isinstance(row, list) or len(row) != 2 for row in values)
    ):
        raise ValueError("invalid gaze map dimensions")
    return np.array([[number(value) for value in row] for row in values])


def load(
    path: Path, fit: Source, args: argparse.Namespace, layout: list[tuple]
) -> tuple[Models, Record]:
    profile = document(local(path), expected_hash=getattr(args, "expected_hash", None))
    if not isinstance(profile, dict) or profile.pop("sha256", None) != digest(profile):
        raise ValueError("damaged gaze profile")
    if any(profile.get(k) != v for k, v in binding(fit, args).items()):
        raise ValueError("profile does not match calibration session, mode or timing")
    shape, pixel_format, effects = profile["layout"]
    layout.append((tuple(shape), pixel_format, effects))
    return (matrix(profile["right"]), matrix(profile["left"])), profile["coverage"]
