"""Camera identity and calibration in the original, unmirrored pixel grid."""

import json
import re
from dataclasses import fields
from datetime import datetime
from pathlib import Path

import numpy as np

from .files import Record, _unique, child, integer, number
from .normalization import Camera


def _lens_mode(mode: Record) -> Record:
    effects = {k: v for k, v in mode["effects"].items() if k != "edgeLight"}
    return {**mode, "effects": effects}


def profile_camera(profile: Record, mode: Record) -> Camera:
    if (
        integer(profile["version"]) != 1
        or _lens_mode(profile["mode"]) != _lens_mode(mode)
        or mode["zoom"] == "unknown"
        or profile["source"] != "checkerboard"
        or mode["effects"].get("centerStage")
        or not 6 <= len(profile["viewRMS"]) <= 24
        or number(profile["maxRMS"]) <= 0
        or any(
            not 0 <= number(r) <= profile["maxRMS"]
            for r in [*profile["viewRMS"], profile["rms"], profile["heldOutRMS"]]
        )
    ):
        raise ValueError("invalid calibration or camera mode mismatch")
    lens = Camera(
        integer(profile["width"]),
        integer(profile["height"]),
        *[number(profile[f.name]) for f in fields(Camera)[2:]],
    )
    if (lens.width, lens.height) != (mode["width"], mode["height"]):
        raise ValueError("calibration size mismatch")
    grid = np.mgrid[0:1:9j, 0:1:9j].reshape(2, -1).T
    lens.rays(grid * [lens.width, lens.height])
    return lens


def metadata_bytes(directory: Path) -> bytes:
    path = child(directory, "camera.json")
    if not path.exists():
        return b""
    with path.open("rb") as handle:
        raw = handle.read(65537)
    if not 0 < len(raw) <= 65536:
        raise ValueError("invalid camera metadata size")
    return raw


def validate_placement(metadata: Record) -> None:
    if "placement" not in metadata:
        return
    pose = metadata["placement"]
    label = metadata.get("position")
    if (
        not isinstance(label, str)
        or not label.strip()
        or label.startswith("--")
        or len(label.encode()) > 128
        or not isinstance(pose, dict)
        or pose.get("source") not in ("planned", "measured")
        or any(abs(number(pose.get(k))) > 5000 for k in ("x", "y", "z"))
        or any(abs(number(pose.get(k))) >= 90 for k in ("yaw", "pitch"))
        or abs(number(pose.get("roll"))) > 180
    ):
        raise ValueError("invalid camera placement")


def validate_metadata(raw: bytes, end: Record, first: Record) -> Record:
    value = json.loads(raw, object_pairs_hook=_unique)
    mode = value["mode"]
    plane = first["planes"][0]
    if (
        integer(value["version"]) != 1
        or value["sessionID"] != end["sessionID"]
        or not re.fullmatch("[0-9a-f]{64}", mode["cameraKey"])
        or not mode["configuration"]
        or integer(mode["width"]) != plane["width"]
        or integer(mode["height"]) != plane["height"]
        or integer(mode["pixelFormat"]) != first["pixelFormat"]
        or mode["effects"] != first["effects"]
        or type(value["synthetic"]) is not bool
        or type(value["hostClock"]) is not bool
        or datetime.fromisoformat(value["started"]).tzinfo is None
        or number(value.get("distanceMM", 1)) <= 0
    ):
        raise ValueError("inconsistent camera metadata")
    if ("plannedTargets" in value) != (end["targetsSHA256"] != "none"):
        raise ValueError("inconsistent target plan")
    if "position" in value:
        position = value["position"]
        if not isinstance(position, str) or not position.strip() or len(position.encode()) > 128:
            raise ValueError("invalid camera position")
    validate_placement(value)
    if "screenCornersMM" in value:
        screen_point(value["screenCornersMM"], 0, 0)
    if "profile" in value:
        if value["synthetic"] or integer(value["changes"]) != 0:
            raise ValueError("calibration requires one stable physical mode")
        profile = json.loads(value["profile"], object_pairs_hook=_unique)
        if not re.fullmatch("[0-9a-f]{64}", profile["indexSHA256"]):
            raise ValueError("invalid pattern checksum")
        profile_camera(profile, mode)
    return value


def check_catalog(item: Record, metadata: Record) -> str:
    mode = metadata["mode"]
    expected = {
        "camera_key": mode["cameraKey"],
        "day": datetime.fromisoformat(metadata["started"]).date().isoformat(),
        "mode": mode["configuration"],
        "planned_targets": metadata.get("plannedTargets"),
    }
    if "activeFormat" in mode:
        rate = 1 / number(mode["activeFormat"]["minimumSeconds"])
        if abs(float(item["fps"]) - rate) > 0.001:
            raise ValueError("catalog rate does not match active camera format")
    if any(item[k] != value for k, value in expected.items() if k in item):
        raise ValueError("catalog does not match captured camera or plan")
    return mode["cameraKey"]


def screen_point(corners: list[float], x: float, y: float) -> tuple[float, float, float]:
    if len(corners) != 9:
        raise ValueError("expected three measured screen corners")
    origin, right, down = np.array([number(v) for v in corners]).reshape(3, 3)
    u, v = right - origin, down - origin
    scale = np.linalg.norm(u) * np.linalg.norm(v)
    if not scale > 0 or not abs(u @ v) < 0.01 * scale:
        raise ValueError("screen axes must be perpendicular")
    a, b, c = origin + x * u + y * v
    return float(a), float(b), float(c)
