"""Test the catalog-to-report boundary with generated samples and known detector rows."""

import argparse
import hashlib
import json
from pathlib import Path
from uuid import uuid4

import pytest

from eyelevel_data import gaze
from eyelevel_data.core import Source
from eyelevel_data.files import Record
from eyelevel_data.irises import with_irises

POINTS = [(0.05, 0.05), (0.95, 0.05), (0.5, 0.95), (0.5, 0.5)]


def lines(items: list[Record]) -> bytes:
    return b"".join(json.dumps(item).encode() + b"\n" for item in items)


def target_log(session: str) -> bytes:
    header = {
        "sessionID": session,
        "captureTimestampsOnHostClock": True,
        "displayName": "Test",
        "widthMillimeters": 400,
        "heightMillimeters": 200,
        "widthPoints": 1000,
        "heightPoints": 500,
        "widthPixels": 2000,
        "heightPixels": 1000,
        "symbolPoints": 14,
        "topInsetPoints": 0,
    }
    events = []
    for i, (x, y) in enumerate(POINTS):
        target = {"index": i, "x": x, "y": y, "orientation": "left"}
        events.extend(
            [
                {"event": {"kind": "shown", "target": target, "hostSeconds": 2 * i}},
                {
                    "event": {
                        "kind": "answered",
                        "target": target,
                        "hostSeconds": 2 * i + 1,
                        "answer": "left",
                    }
                },
            ]
        )
    return lines([{"session": header}, *events, {"end": len(events)}])


def stream(root: Path, split: str, day: int) -> Path:
    directory = root / split / "cam"
    directory.mkdir(parents=True)
    session = str(uuid4()).upper()
    log = target_log(session)
    (directory.parent / "targets.jsonl").write_bytes(log)
    target = hashlib.sha256(log).hexdigest()
    pixels = bytes(6)
    frames = []
    for i in range(211):
        planes = [
            {
                "width": w,
                "height": w,
                "bytesPerRow": 2,
                "offset": 6 * i + start,
                "storedLength": size,
                "rawLength": size,
            }
            for w, start, size in [(2, 0, 4), (1, 4, 2)]
        ]
        frames.append(
            {
                "frame": {
                    "index": i,
                    "presentationValue": i,
                    "presentationTimescale": 30,
                    "hostSeconds": i / 30,
                    "pixelFormat": 875704438,
                    "planes": planes,
                    "effects": {},
                    "attachments": {},
                    "sha256": hashlib.sha256(pixels).hexdigest(),
                }
            }
        )
    body = lines(frames)
    end = {
        "frames": len(frames),
        "bytes": len(frames) * 6,
        "dropped": 0,
        "sessionID": session,
        "targetsSHA256": target,
        "indexSHA256": hashlib.sha256(body + f"{session}\n{target}\n".encode()).hexdigest(),
    }
    (directory / "frames.bin").write_bytes(pixels * len(frames))
    (directory / "index.jsonl").write_bytes(body + lines([{"end": end}]))
    path = directory.parent / "catalog.json"
    path.write_text(
        json.dumps(
            [
                {
                    "path": "cam",
                    "split": split,
                    "day": f"2026-01-0{day}",
                    "fps": 30,
                    "mode": "720p",
                    "camera_key": "one",
                }
            ]
        )
    )
    return path


def rows(source: Source):
    shift = 0 if source.stream.split == "train" else 0.05
    for i in range(211):
        x, y = POINTS[i // 60]
        fit = {
            "x": 47.5 + 12 * (x - 0.5 + shift),
            "y": 31.5 + 12 * (y - 0.5),
            "radius": 12,
            "quality": 0.8,
        }
        eye = {
            "reading": {"state": "visible", "fit": fit, "raw": fit},
            "center": [50, 30],
            "radius": 12,
        }
        yield json.dumps(
            {
                "version": 2,
                "session": source.stream.session,
                "camera": "cam",
                "index": i,
                "pts": i,
                "scale": 30,
                "irises": {"phase": "open", "right": eye, "left": eye},
            }
        )


def test_catalog_to_score(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    first = stream(root, "train", 1)
    second = stream(root, "evaluator", 2)
    monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
    args = argparse.Namespace(host=None, settle=0.3, geometry_mm=[400, 200, 500, 0, 0, 64])
    result = gaze.score(first, second, args)
    assert result["evaluation"]["eligible"] == 4
    assert result["errors"]["binocular"]["screen_px"]["median"] == pytest.approx(100)
    assert result["errors"]["binocular"]["direction_deg"]["median"] > 0
    assert len(result["errors"]["binocular"]["positions"]) == 4
    (second.parent / "cam/frames.bin").write_bytes(bytes(5))
    with pytest.raises(ValueError, match="invalid stored length"):
        gaze.score(first, second, args)


def test_record_catalog_and_failure(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from eyelevel_data import gaze_capture

    monkeypatch.setattr(gaze_capture, "ROOT", tmp_path)

    def capture(folder, camera, mode, seconds, count):
        assert (camera, mode, seconds, count) == ("device-id", "1280x720", 1, 4)
        stream(folder, "train", 1)
        return "active 1280x720:1"

    monkeypatch.setattr(gaze_capture, "capture", capture)
    path = gaze_capture.record("train", "device-id", "1280x720", 1, 4)
    assert "device-id" not in path.read_text()
    assert gaze_capture.check_session(path).stream.camera == "cam"
    assert path.stat().st_mode & 0o077 == 0
    with pytest.raises(ValueError, match="invalid recording format"):
        gaze_capture.record("train", "device-id", "unknown", 1, 4)
