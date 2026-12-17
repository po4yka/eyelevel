"""Read the local auxiliary eye crops. Keep uncertain frames in time order."""

import csv
import hashlib
from collections.abc import Iterator
from datetime import date
from fractions import Fraction
from functools import partial
from pathlib import Path

import numpy as np

from .core import Array, Cadence, Dataset, Frame, Source, Stream
from .files import Record, child, document, local, number
from .iris_review import apply_review, read_review

# The manifest has one SHA-256 for the movie and one for each file that the reader loads beside it.
_DERIVED = {"frames.csv", "eyes.npy", "quality.npz", "mesh.npz"}

_FLAGS = {
    "face",
    "gap_before",
    "blink_candidate",
    "sustained_narrow",
    "blink_transition",
    "both_open",
    "iris_pair",
    "pose_in_range",
    "eyes_disagree",
    "pixel_check",
    "isolated_direction",
    "near_reference",
    "camera_candidate",
    "left_valid",
    "right_valid",
    "left_iris_reliable",
    "right_iris_reliable",
}
_CATEGORIES = {"horizontal", "vertical", "right_state", "left_state"}


def _value(key: str, value: str) -> object:
    if key in _FLAGS:
        if value not in ("True", "False"):
            raise ValueError("invalid flag")
        return value == "True"
    if key in _CATEGORIES:
        return value
    if key in {"frame", "pts", "blink_id"}:
        return int(value)
    return number(float(value)) if value else None


def _labels(directory: Path) -> Iterator[Record]:
    with child(directory, "frames.csv").open(newline="") as src:
        reader = csv.reader(src, strict=True)
        keys = next(reader, [])
        required = _FLAGS | _CATEGORIES | {"frame", "pts", "time_s", "blink_id"}
        required.update(
            f"{side}_iris_{field}"
            for side in ("left", "right")
            for field in ("x", "y", "u", "v", "diameter_px")
        )
        if {"iris_review", "left_review_uv", "right_review_uv"}.intersection(keys):
            raise ValueError("reserved iris review field")
        if not required.issubset(keys) or len(set(keys)) != len(keys):
            raise ValueError("invalid frame header")
        for row in reader:
            yield {k: _value(k, v) for k, v in zip(keys, row, strict=True)}


def _validate(row: Record, intent: str, valid: Array) -> None:
    if row["blink_id"] < 0 or row["blink_candidate"] != (row["blink_id"] > 0):
        raise ValueError("invalid blink identity")
    if any(row[k] for k in ("blink_candidate", "blink_transition", "sustained_narrow")) and (
        row["both_open"] or row["left_iris_reliable"] or row["right_iris_reliable"]
    ):
        raise ValueError("iris during closure")
    for side, available in zip(("right", "left"), valid, strict=True):
        if row[side + "_valid"] != available:
            raise ValueError("inconsistent patch mask")
        reliable = row[side + "_iris_reliable"]
        if reliable and (not available or not row["face"]):
            raise ValueError("iris without a patch")
        for suffix in ("x", "y", "u", "v", "diameter_px"):
            if (row[side + "_iris_" + suffix] is not None) != reliable:
                raise ValueError("inconsistent iris coordinates")
    if row["iris_pair"] != (row["right_iris_reliable"] and row["left_iris_reliable"]):
        raise ValueError("inconsistent iris mask")
    _direction(row, intent)


def _direction(row: Record, intent: str) -> None:
    pair = row["horizontal"], row["vertical"]
    if pair[0] not in ("near", "unknown", "image_left", "image_right") or pair[1] not in (
        "near",
        "unknown",
        "up",
        "down",
    ):
        raise ValueError("invalid direction")
    if row["near_reference"] != (pair == ("near", "near")) or row["camera_candidate"] != (
        row["near_reference"] and intent == "camera"
    ):
        raise ValueError("inconsistent camera label")
    if pair != ("unknown", "unknown") and ("unknown" in pair or not _eligible(row)):
        raise ValueError("unreliable direction")


def _eligible(row: Record) -> bool:
    return all(
        row[k] for k in ("face", "iris_pair", "both_open", "pose_in_range", "pixel_check")
    ) and not any(
        row[k]
        for k in (
            "eyes_disagree",
            "isolated_direction",
            "blink_candidate",
            "blink_transition",
            "sustained_narrow",
        )
    )


def _arrays(directory: Path) -> tuple[Array, Array, Array, Array]:
    eyes = np.load(child(directory, "eyes.npy"), mmap_mode="r", allow_pickle=False)
    with np.load(child(directory, "quality.npz"), allow_pickle=False) as quality:
        pts, valid, matrices = quality["pts"], quality["valid"], quality["patch_to_frame"]
    n = len(pts)
    if not n or pts.shape != (n,) or pts.dtype.kind != "i" or np.any(pts[1:] <= pts[:-1]):
        raise ValueError("invalid presentation times")
    if eyes.dtype != np.uint8 or eyes.shape != (n, 2, 64, 96):
        raise ValueError("invalid eye array")
    if valid.dtype != np.bool_ or valid.shape != (n, 2) or matrices.shape != (n, 2, 2, 3):
        raise ValueError("invalid eye metadata")
    if not np.isfinite(matrices[valid]).all():
        raise ValueError("invalid patch transform")
    with np.load(child(directory, "mesh.npz"), allow_pickle=False) as mesh:
        if not np.array_equal(mesh["pts"], pts):
            raise ValueError("mesh timestamps do not match")
    return eyes, pts, valid, matrices


def _read(stream: Stream, movie: Path, scale: Fraction, digests: Record) -> Iterator[Frame]:
    for name, digest in digests.items():
        with child(movie.parent, name).open("rb") as src:
            if hashlib.file_digest(src, "sha256").hexdigest() != digest:
                raise ValueError(f"{name} checksum mismatch")
    eyes, pts, valid, matrices = _arrays(movie.parent)
    reviews = (
        read_review(child(movie.parent, "centers.csv"), stream.session, pts, scale)
        if "centers.csv" in digests
        else {}
    )
    previous = None
    cadence = Cadence()
    for i, (tick, row) in enumerate(zip(pts, _labels(movie.parent), strict=True)):
        time = int(tick) * scale
        if (
            row["frame"] != i
            or row["pts"] != tick
            or row["time_s"] is None
            or abs(float(time) - row["time_s"]) > 1e-6
        ):
            raise ValueError("frame identity mismatch")
        if not np.array_equal(eyes[i].any(axis=(1, 2)), valid[i]):
            raise ValueError("invalid eye pixels")
        _validate(row, stream.intent, valid[i])
        row["patch_to_frame"] = matrices[i]
        if i in reviews:
            apply_review(row, reviews[i])
        delta = None if previous is None else time - previous
        reset = cadence.gap(delta, row["gap_before"])
        yield Frame(stream, i, time, delta, reset, (eyes[i],), row)
        previous = time


def auxiliary(root: Path) -> Dataset:
    """Open a manifest of auxiliary crops. A clip is not a calibrated session."""
    root = local(root)
    sources = []
    hashes = set()
    folders = set()
    for entry in document(child(root, "manifest.json")):
        if entry["split"] != "auxiliary_only" or entry["intent"] not in {"camera", "free"}:
            raise ValueError("invalid auxiliary assignment")
        movie = child(root, entry["path"])
        scale = Fraction(entry["time_base"])
        digest = entry["sha256"]
        files = entry["files"]
        if not isinstance(files, dict) or set(files) not in (_DERIVED, _DERIVED | {"centers.csv"}):
            raise ValueError("invalid clip files")
        # The arrays beside a movie have no clip name: a second clip would read the same files.
        if scale <= 0 or digest in hashes or movie.parent in folders or movie.stem != entry["id"]:
            raise ValueError("invalid or duplicate clip")
        hashes.add(digest)
        folders.add(movie.parent)
        stream = Stream(
            entry["id"],
            "video",
            date.fromisoformat(entry["group_day"]),
            entry["split"],
            entry["intent"],
        )
        digests = {movie.name: digest} | files
        sources.append(Source(stream, partial(_read, stream, movie, scale, digests)))
    return Dataset(sources)
