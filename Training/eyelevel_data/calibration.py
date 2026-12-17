"""Calibrate a camera from a local pattern recording and four clicks per view."""

import argparse
import json
import os
from dataclasses import asdict
from pathlib import Path

import numpy as np

from . import planes
from .camera import profile_camera
from .core import Array
from .files import Record, child, document, integer, local, number, records
from .lens_fit import homography, solve
from .recorder import _scan


def board(spec: Record) -> Array:
    cols, rows = integer(spec["columns"]), integer(spec["rows"])
    if not (min(cols, rows) >= 3 and cols * rows <= 120 and number(spec["squareMM"]) > 0):
        raise ValueError("invalid board dimensions")
    grid = np.indices((rows, cols))[::-1].reshape(2, -1).T
    return (grid - grid.mean(axis=0)) / max(rows, cols)


def corners(image: Array, grid: Array, marks: Array) -> Array:
    """Interpolate the inner lattice and intersect the local edge normals."""
    if marks.shape != (4, 2) or not np.isfinite(marks).all():
        raise ValueError("expected four inner corners in clockwise order")
    x, y = grid.max(axis=0)
    h = homography(np.array([[-x, -y], [x, -y], [x, y], [-x, y]]), marks)
    projected = grid @ h[:, :2].T + h[:, 2]
    initial = projected[:, :2] / projected[:, 2:]
    spacing = np.linalg.norm(initial[:, None] - initial[None, :], axis=-1)
    radius = min(12, int(np.min(spacing + np.eye(len(grid)) * 1e6) * 0.38))
    if radius < 4:
        raise ValueError("board is too small or corners coincide")
    return np.stack([refine_corner(image, p, radius) for p in initial])


def refine_corner(image: Array, start: Array, radius: int) -> Array:
    point = start.copy()
    for _ in range(16):
        x, y = np.floor(point).astype(int)
        if not (
            radius < x < image.shape[1] - radius - 1 and radius < y < image.shape[0] - radius - 1
        ):
            raise ValueError("corner outside image")
        patch = image[y - radius - 1 : y + radius + 2, x - radius - 1 : x + radius + 2].astype(
            float
        )
        gradients = np.stack([np.gradient(patch, axis=1), np.gradient(patch, axis=0)], axis=-1)[
            1:-1, 1:-1
        ].reshape(-1, 2)
        coords = (
            np.indices((2 * radius + 1,) * 2)[::-1].reshape(2, -1).T - radius + [x + 0.5, y + 0.5]
        )
        weights = np.exp(-np.sum((coords - point) ** 2, axis=1) / (radius * 0.7) ** 2)
        matrix = gradients.T * weights
        normal = matrix @ gradients
        if np.linalg.cond(normal) > 20 or np.ptp(patch) < 12:
            raise ValueError("no distinct corner near mark")
        updated = np.linalg.solve(normal, matrix @ np.sum(gradients * coords, axis=1))
        if np.linalg.norm(updated - start) > radius:
            raise ValueError("corner too far from mark")
        if np.linalg.norm(updated - point) < 0.01:
            return updated
        point = updated
    raise ValueError("corner did not converge")


def _select(image: Array, grid: Array, view: Record) -> Array:
    if "corners" not in view:
        from .board_picker import pick

        view["corners"] = pick(image, view["frame"], lambda marks: corners(image, grid, marks))
    return corners(image, grid, np.asarray(view["corners"], dtype=float))


def observations(folder: Path, spec: Record, grid: Array) -> Array:
    views = spec["views"]
    indexes = [integer(v["frame"]) for v in views]
    if not 6 <= len(views) <= 24 or sorted(set(indexes)) != indexes or indexes[0] < 0:
        raise ValueError("use 6 to 24 distinct views in capture order")
    result = []
    with child(folder, "frames.bin").open("rb") as src:
        for _, key, entry in records(child(folder, "index.jsonl")):
            if key != "frame":
                continue
            image = planes.decode(src, entry)[0]
            if entry["index"] in indexes:
                result.append(_select(image, grid, views[len(result)]))
    if len(result) != len(views):
        raise ValueError("missing calibration frame")
    return np.stack(result)


def fit(spec: Record, mode: Record, pixels: Array, limit: float) -> Record:
    n = integer(spec["trainViews"])
    if not 4 <= n <= len(pixels) - 2 or number(limit) <= 0:
        raise ValueError(
            "need at least four fit and two independent check views and a positive limit"
        )
    size = mode["width"], mode["height"]
    if np.any(pixels < 0) or np.any(pixels >= size) or not np.isfinite(pixels).all():
        raise ValueError("invalid calibration pixels")
    if len(np.unique(pixels.round(1), axis=0)) != len(pixels):
        raise ValueError("duplicate board pose")
    lens, train, check = solve(board(spec), pixels, size, n)
    errors = np.concatenate((train, check))
    if not np.isfinite(errors).all() or errors.max() > limit:
        raise ValueError(f"worst view RMS {errors.max():.4f} px exceeds limit {limit}")
    profile = {
        **{k: float(v) if isinstance(v, np.floating) else v for k, v in asdict(lens).items()},
        "version": 1,
        "source": "checkerboard",
        "mode": mode,
        "rms": float(np.sqrt(np.mean(train**2))),
        "heldOutRMS": float(np.sqrt(np.mean(check**2))),
        "viewRMS": errors.tolist(),
        "maxRMS": limit,
        "board": {k: spec[k] for k in ("columns", "rows", "squareMM", "trainViews")},
        "views": [{k: v[k] for k in ("frame", "corners") if k in v} for v in spec["views"]],
    }
    profile_camera(profile, mode)
    return profile


def calibrate(directory: Path, marks: Path, limit: float) -> Record:
    folder = local(directory)
    end, log = _scan(folder)
    metadata = end.get("camera")
    if not metadata or metadata["synthetic"] or log or end["dropped"]:
        raise ValueError("use a complete physical pattern recording without targets or drops")
    mode = metadata["mode"]
    if metadata["changes"] or metadata["gaps"] or mode["effects"].get("centerStage"):
        raise ValueError("unstable camera or automatic framing")
    if mode["zoom"] == "unknown":
        raise ValueError("confirm --zoom-setting when recording the pattern")
    spec = document(local(marks))
    if spec["sessionID"] != end["sessionID"]:
        raise ValueError("marks belong to another recording")
    pixels = observations(folder, spec, board(spec))
    profile = fit(spec, mode, pixels, limit)
    profile.update(sessionID=end["sessionID"], indexSHA256=end["indexSHA256"])
    return profile


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stream", type=Path)
    parser.add_argument("marks", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument(
        "--max-rms", type=float, required=True, help="Maximum RMS per view in pixels"
    )
    args = parser.parse_args()
    try:
        output = child(local(args.output.parent), args.output.name)
        profile = calibrate(args.stream, args.marks, args.max_rms)
        data = json.dumps(profile, allow_nan=False, sort_keys=True)
        if len(data.encode()) > 16384:
            raise ValueError("oversized camera profile")
        with output.open("x") as dest:
            os.fchmod(dest.fileno(), 0o600)
            dest.write(data)
        print(f"Fit RMS {profile['rms']:.4f} px, held-out RMS {profile['heldOutRMS']:.4f} px")
    except (ValueError, KeyError, TypeError, OSError, np.linalg.LinAlgError) as exc:
        parser.exit(1, f"Cannot calibrate: {exc}\n")


if __name__ == "__main__":
    main()
