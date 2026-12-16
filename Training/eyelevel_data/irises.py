"""Detect irises in auxiliary patches with a local Eyelevel host executable."""

import argparse
import json
import struct
import subprocess
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

import numpy as np

from .auxiliary import auxiliary
from .core import Array, Frame, Window

_SIDES = ("right", "left")


@dataclass(frozen=True, slots=True)
class Eye:
    state: str
    xy: tuple[float, float] | None = None
    radius: float | None = None
    quality: float | None = None
    uv: tuple[float, float] | None = None
    raw_uv: tuple[float, float] | None = None
    motion: tuple[float, float] | None = None


@dataclass(frozen=True, slots=True)
class IrisSequence:
    xy: Array
    radius: Array
    quality: Array
    uv: Array
    raw_uv: Array
    motion: Array
    valid: Array
    state: Array


def _packet(frame: Frame, reset: bool) -> bytes:
    if frame.stream.split != "auxiliary_only" or len(frame.planes) != 1:
        raise ValueError("expected auxiliary eye patches")
    pixels = frame.planes[0]
    if pixels.shape != (2, 64, 96) or pixels.dtype != np.uint8:
        raise ValueError("invalid eye patch layout")
    row = frame.labels
    openings = []
    for side in _SIDES:
        opening = row.get(side + "_opening_ratio")
        valid = row["face"] and row[side + "_valid"]
        openings.append(float(opening) if valid and opening is not None else -1.0)
    return struct.pack("<dff?", float(frame.time), *openings, reset) + pixels.tobytes()


def _uv(fit: dict[str, float]) -> tuple[float, float]:
    x, y = fit["x"], fit["y"]
    if not (0 <= x < 96 and 0 <= y < 64 and 0 < fit["radius"] < 32 and 0 <= fit["quality"] <= 1):
        raise ValueError("invalid iris fit")
    return (x - 47.5) / 64, (y - 31.5) / 64


def _eye(data: dict[str, Any], transform: Array) -> Eye:
    state = data["state"]
    if state in {"blink", "missing", "narrow", "weak"} and not (
        {"fit", "raw", "motion"} & data.keys()
    ):
        return Eye(state)
    if state != "visible":
        raise ValueError("invalid iris state")
    fit = data["fit"]
    uv = _uv(fit)
    raw = _uv(data["raw"])
    x, y = transform @ [fit["x"], fit["y"], 1]
    radius = float(np.linalg.norm(transform[:, 0])) * fit["radius"]
    if not np.isfinite([x, y, radius]).all() or radius <= 0:
        raise ValueError("invalid iris projection")
    delta = data.get("motion")
    if delta is not None and (len(delta) != 2 or not np.isfinite(delta).all()):
        raise ValueError("invalid iris motion")
    motion = None if delta is None else (delta[0], delta[1])
    return Eye(state, (x, y), radius, fit["quality"], uv, raw, motion)


def with_irises(frames: Iterable[Frame], host: Path) -> Iterator[Frame]:
    """Use one request at a time. Never pass iris labels or blink decisions to the detector."""
    command = [str(host.resolve(strict=True)), "--check-irises", "--patches"]
    previous = None
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        if proc.stdin is None or proc.stdout is None:
            raise RuntimeError("cannot start local iris detector")
        for frame in frames:
            reset = frame.reset or previous is None or frame.stream != previous.stream
            if previous is not None and frame.index != previous.index + 1:
                reset = True
            if "iris_detection" in frame.labels:
                raise ValueError("duplicate iris detection")
            proc.stdin.write(_packet(frame, reset))
            proc.stdin.flush()
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError("iris detector exited before reply")
            result = json.loads(line)
            matrices = frame.labels["patch_to_frame"]
            eyes = tuple(_eye(result[side], matrices[i]) for i, side in enumerate(_SIDES))
            yield replace(frame, labels={**frame.labels, "iris_detection": eyes})
            previous = frame
        proc.stdin.close()
        if proc.stdout.read(1) or proc.wait() != 0:
            raise RuntimeError("invalid end of iris stream")


def prepare_irises(window: Window) -> IrisSequence:
    """Keep missing coordinates and motion as NaN. Preserve right, left order."""
    rows = [f.labels["iris_detection"] for f in window.frames]

    def field(name: str, width: int = 1) -> Array:
        empty = np.nan if width == 1 else (np.nan, np.nan)
        values = [[getattr(eye, name) for eye in row] for row in rows]
        return np.array(
            [[v if v is not None else empty for v in row] for row in values], np.float32
        )

    xy = field("xy", 2)
    return IrisSequence(
        xy,
        field("radius"),
        field("quality"),
        field("uv", 2),
        field("raw_uv", 2),
        field("motion", 2),
        np.isfinite(xy).all(axis=-1),
        np.array([[eye.state for eye in row] for row in rows]),
    )


def evaluate(frames: Iterable[Frame]) -> dict[str, Any]:
    """Compare only with reliable auxiliary centers. Report coverage separately."""
    errors = []
    count = visible = references = blink_eyes = visible_in_blink = 0
    for frame in frames:
        row = frame.labels
        count += 1
        for side, eye in zip(_SIDES, row["iris_detection"], strict=True):
            visible += int(eye.xy is not None)
            if row["blink_candidate"]:
                blink_eyes += 1
                visible_in_blink += int(eye.xy is not None)
            if not row[side + "_iris_reliable"]:
                continue
            references += 1
            if eye.xy is not None:
                target = [row[side + "_iris_x"], row[side + "_iris_y"]]
                diameter = row[side + "_iris_diameter_px"]
                if diameter <= 0:
                    raise ValueError("invalid reference diameter")
                errors.append(float(np.linalg.norm(np.subtract(eye.xy, target))) / diameter)
    return {
        "frames": count,
        "visible": visible,
        "reference": references,
        "matched": len(errors),
        "blink_eyes": blink_eyes,
        "visible_in_blink": visible_in_blink,
        "error_diameters_p50_p90": np.percentile(errors, [50, 90]).tolist() if errors else None,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", type=Path, required=True)
    parser.add_argument("--auxiliary", type=Path, required=True)
    parser.add_argument("--session")
    args = parser.parse_args()
    frames = auxiliary(args.auxiliary).frames("auxiliary_only", session=args.session)
    print(json.dumps(evaluate(with_irises(frames, args.host)), allow_nan=False))


if __name__ == "__main__":
    main()
