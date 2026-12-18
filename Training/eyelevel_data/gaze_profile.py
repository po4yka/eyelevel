"""Freeze the two affine maps before the operator selects evaluation recordings."""

import argparse
import hashlib
import json
from pathlib import Path

import numpy as np

from . import gaze, head_gaze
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
    elif fit.stream.split != "train" or fit.stream.intent not in (
        "pilot",
        "grid",
        "unknown",
        "head",
    ):
        raise ValueError("expected personal training fixations")


def timing(args: argparse.Namespace) -> None:
    if not 0 <= args.settle < 5 or not 0 <= args.timing_margin_ms < (5 - args.settle) * 500:
        raise ValueError("invalid fixation timing")


def binding(fit: Source, args: argparse.Namespace) -> Record:
    if not fit.directory:
        raise ValueError("missing calibration recording")
    with child(fit.directory, "index.jsonl").open("rb") as index:
        fingerprint = hashlib.file_digest(index, "sha256").hexdigest()
    return {
        "version": 2 if fit.stream.intent == "head" else 1,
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


def eye(samples: list[Sample], side: int, motion: bool) -> Record:
    visible = [s for s in samples if s.eyes[side] is not None]
    try:
        if motion:
            matrix, baseline = head_gaze.fit(samples, side)
        else:
            matrix, baseline = calibrate(samples, side), None
    except ValueError as exc:
        name = "Right" if side == 0 else "Left"
        raise ValueError(f"{name} eye: {exc}. Keep both eyes visible.") from exc
    return {
        "matrix": matrix.tolist(),
        **({"baseline": baseline.tolist()} if baseline is not None else {}),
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
    return build(identity, samples, coverage, layout)


def build(identity: Record, samples: list[Sample], coverage: Record, layout: list[tuple]) -> Record:
    motion = identity["version"] == 2
    bounds = head_gaze.limits(samples) if motion else None
    if bounds:
        samples = head_gaze.restrict(samples, bounds)
    profile = {
        **identity,
        **({"head": bounds} if bounds else {}),
        "coverage": coverage,
        "right": eye(samples, 0, motion),
        "left": eye(samples, 1, motion),
        "layout": layout[0],
    }
    return {**profile, "sha256": digest(profile)}


def matrix(values: list, rows: int) -> Array:
    if (
        not isinstance(values, list)
        or len(values) != rows
        or any(not isinstance(row, list) or len(row) != 2 for row in values)
    ):
        raise ValueError("invalid gaze map dimensions")
    return np.array([[number(value) for value in row] for row in values])


def load(path: Path, fit: Source, args: argparse.Namespace, layout: list[tuple]) -> Record:
    profile = document(local(path), expected_hash=getattr(args, "expected_hash", None))
    if not isinstance(profile, dict) or profile.pop("sha256", None) != digest(profile):
        raise ValueError("damaged gaze profile")
    if any(profile.get(k) != v for k, v in binding(fit, args).items()):
        raise ValueError("profile does not match calibration session, mode or timing")
    shape, pixel_format, effects = profile["layout"]
    layout.append((tuple(shape), pixel_format, effects))
    if profile["version"] == 2:
        head_gaze.restrict([], profile["head"])
        models(profile, "baseline")
    models(profile)
    return profile


def models(profile: Record, field: str = "matrix") -> Models:
    rows = 9 if profile["version"] == 2 and field == "matrix" else 3
    return matrix(profile["right"][field], rows), matrix(profile["left"][field], rows)
