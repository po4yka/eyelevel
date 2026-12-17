"""Exercise the full calibration path with rendered boards in the physical stream format."""

import hashlib
import json
from pathlib import Path
from uuid import uuid4

import numpy as np
import pytest

from eyelevel_data.calibration import calibrate
from eyelevel_data.files import Record

WIDTH, HEIGHT = 640, 360


def render(index: int) -> tuple[bytes, Record]:
    # Synthetic pinhole with independent x and y rotations and zero lens distortion.
    a, b = (index % 3 - 1) * 0.35, (index // 3 - 1) * 0.27
    axes = np.array(
        [
            [np.cos(a), np.sin(a) * np.sin(b), (index % 2 - 0.5) * 0.53],
            [0, np.cos(b), (index % 3 - 1) * 0.11],
            [-np.sin(a), np.cos(a) * np.sin(b), 1.4 + index * 0.015],
        ]
    )
    projection = np.array([[480, 0, 320], [0, 480, 180], [0, 0, 1]]) @ axes
    corners = np.array([[-4, -2.5, 9], [4, -2.5, 9], [4, 2.5, 9], [-4, 2.5, 9]]) @ projection.T
    marks = (corners[:, :2] / corners[:, 2:]).tolist()
    y, x = np.indices((HEIGHT, WIDTH))
    u, v, w = np.linalg.inv(projection) @ np.stack(
        (x.ravel() + 0.5, y.ravel() + 0.5, np.ones(x.size))
    )
    codes = (np.floor(9 * u / w) + np.floor(9 * v / w + 2.5)) % 2
    luma = (codes * 200 + 20).astype(np.uint8).tobytes()
    return luma + bytes(len(luma) // 2), {"frame": index, "corners": marks}


def entry(index: int, pixels: bytes) -> bytes:
    size = WIDTH * HEIGHT
    planes = [
        {
            "width": w,
            "height": h,
            "bytesPerRow": WIDTH,
            "storedLength": length,
            "rawLength": length,
            "offset": index * len(pixels) + offset,
        }
        for w, h, length, offset in [
            (WIDTH, HEIGHT, size, 0),
            (WIDTH // 2, HEIGHT // 2, size // 2, size),
        ]
    ]
    frame = {
        "index": index,
        "presentationValue": index,
        "presentationTimescale": 30,
        "hostSeconds": 10 + index / 30,
        "pixelFormat": 875704438,
        "effects": {},
        "attachments": {},
        "planes": planes,
        "sha256": hashlib.sha256(pixels).hexdigest(),
    }
    return json.dumps({"frame": frame}).encode() + b"\n"


def pattern(folder: Path) -> Path:
    folder.mkdir()
    session = str(uuid4()).upper()
    mode = {
        "width": WIDTH,
        "height": HEIGHT,
        "configuration": "rendered",
        "cameraKey": "a" * 64,
        "pixelFormat": 875704438,
        "effects": {},
        "zoom": "fixed",
    }
    meta = json.dumps(
        {
            "sessionID": session,
            "mode": mode,
            "hostClock": True,
            "version": 1,
            "started": "2026-01-02T03:04:05Z",
            "gaps": 0,
            "changes": 0,
            "synthetic": False,
        }
    ).encode()
    (folder / "camera.json").write_bytes(meta)
    views = []
    lines = b""
    with (folder / "frames.bin").open("wb") as out:
        for i in range(9):
            pixels, marks = render(i)
            out.write(pixels)
            views.append(marks)
            lines += entry(i, pixels)
        size = out.tell()
    digest = hashlib.sha256(lines + meta + f"{session}\nnone\n".encode()).hexdigest()
    end = {
        "sessionID": session,
        "frames": 9,
        "dropped": 0,
        "bytes": size,
        "targetsSHA256": "none",
        "indexSHA256": digest,
    }
    (folder / "index.jsonl").write_bytes(lines + json.dumps({"end": end}).encode() + b"\n")
    path = folder / "marks.json"
    path.write_text(
        json.dumps(
            {
                "sessionID": session,
                "columns": 9,
                "rows": 6,
                "squareMM": 20,
                "trainViews": 7,
                "views": views,
            }
        )
    )
    return path


def test_rendered_recording(tmp_path: Path):
    folder = tmp_path / "data"
    marks = pattern(folder)
    result = calibrate(folder, marks, 0.7)
    assert result["fx"] == pytest.approx(480, abs=12)
    assert result["heldOutRMS"] < 0.6
    assert json.loads(json.dumps(result))["mode"]["zoom"] == "fixed"
    with (folder / "frames.bin").open("r+b") as file:
        file.write(b"X")
    with pytest.raises(ValueError, match="checksum"):
        calibrate(folder, marks, 0.7)
