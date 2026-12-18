"""Load player iris measurements or compare auxiliary patches with Eyelevel."""

import argparse
import json
import struct
import subprocess
from collections.abc import Iterable, Iterator
from dataclasses import dataclass, replace
from fractions import Fraction
from pathlib import Path
from typing import Any

import numpy as np

from .auxiliary import auxiliary
from .blinks import _PHASES
from .core import Array, Frame, Window
from .files import child, detector_row, document, local
from .head_gaze import features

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
        # Without the column each eye is "missing" for the host, and the comparison has no pair.
        if side + "_opening_ratio" not in row:
            raise ValueError("missing opening ratio column")
        opening = row[side + "_opening_ratio"]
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


def with_patch_irises(frames: Iterable[Frame], host: Path) -> Iterator[Frame]:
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


def _mark(mark: dict[str, Any]) -> Eye:
    reading = mark["reading"]
    if reading["state"] != "visible":
        if "center" in mark or "radius" in mark or "normalized" in mark:
            raise ValueError("invalid hidden iris")
        return _eye(reading, np.eye(2, 3))
    x, y = mark["center"]
    radius = mark["radius"]
    if not all(type(v) in (int, float) and 0 <= v <= 65536 for v in (x, y, radius)) or radius <= 0:
        raise ValueError("invalid player iris")
    fit = _eye(reading, np.eye(2, 3))
    return replace(fit, xy=(x, y), radius=radius)


def with_irises(frames: Iterable[Frame], rows: Iterable[str]) -> Iterator[Frame]:
    """Use the exact player positions, without another crop, fit or filter."""
    for frame, line in zip(frames, rows, strict=True):
        try:
            row = detector_row(line, "iris")
            if (
                row["session"] != frame.stream.session
                or row["camera"] != frame.stream.camera
                or any(type(row[k]) is not int for k in ("pts", "scale", "index"))
                or row["scale"] <= 0
                or row["index"] != frame.index
                or Fraction(row["pts"], row["scale"]) != frame.time
                or "iris_detection" in frame.labels
            ):
                raise ValueError("iris frame mismatch")
            pair = row["irises"]
            if pair["phase"] not in _PHASES | {"acquiring", "unavailable"}:
                raise ValueError("invalid iris blink phase")
            eyes = tuple(_mark(pair[side]) for side in _SIDES)
            if pair["phase"] in {"closing", "closed", "prolonged"} and any(e.xy for e in eyes):
                raise ValueError("visible iris during closure")
        except (KeyError, TypeError) as exc:
            raise ValueError("invalid player iris row") from exc
        head = features(pair["head"]) if "head" in pair else None
        yield replace(frame, labels={**frame.labels, "iris_detection": eyes, "head_geometry": head})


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


def compare_paths(frames: Iterable[Frame], host: Path) -> dict[str, Any]:
    """Measure the legacy patch baseline against simultaneous player observations."""

    def baseline():
        for frame in frames:
            labels = dict(frame.labels)
            labels["player"] = labels.pop("iris_detection")
            yield replace(frame, labels=labels)

    distances = []
    compared = 0
    for frame in with_patch_irises(baseline(), host):
        for a, b in zip(frame.labels["player"], frame.labels["iris_detection"], strict=True):
            compared += 1
            if a.xy is not None and b.xy is not None:
                distances.append(float(np.linalg.norm(np.subtract(a.xy, b.xy))))
    return {
        "eyes": compared,
        "matched": len(distances),
        "difference_px_p50_p90": np.percentile(distances, [50, 90]).tolist() if distances else None,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", type=Path, required=True)
    parser.add_argument("--auxiliary", type=Path, required=True)
    parser.add_argument("--session")
    parser.add_argument("--compare-patches", action="store_true")
    args = parser.parse_args()
    root = local(args.auxiliary)
    data = auxiliary(root)
    paths = {
        entry["id"]: child(root, entry["path"]) for entry in document(child(root, "manifest.json"))
    }
    if args.session is not None and args.session not in paths:
        raise ValueError("unknown iris session")
    for session, movie in paths.items():
        if args.session is not None and args.session != session:
            continue
        command = [str(args.host.resolve(strict=True)), "--check-irises", "--frames", str(movie)]
        with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
            if proc.stdout is None:
                raise RuntimeError("cannot start player")
            frames = with_irises(data.frames("auxiliary_only", session=session), proc.stdout)
            result = compare_paths(frames, args.host) if args.compare_patches else evaluate(frames)
            if proc.wait() != 0:
                raise RuntimeError("iris export failed")
            print(json.dumps(result, allow_nan=False))


if __name__ == "__main__":
    main()
