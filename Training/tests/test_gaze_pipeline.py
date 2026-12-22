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

KEY = hashlib.sha256(b"device-id").hexdigest()
POINTS = [(0.05, 0.05), (0.95, 0.05), (0.5, 0.95), (0.5, 0.5)]


def lines(items: list[Record]) -> bytes:
    return b"".join(json.dumps(item).encode() + b"\n" for item in items)


def target_log(session: str) -> bytes:
    header = {
        "sessionID": session,
        "timingSource": "metal-presented-time-v1",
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
    for row in events:
        event = row["event"]
        t = event["hostSeconds"]
        event["timing"] = {
            "requestedSeconds": t,
            "presentedSeconds": t + 0.01,
            "confirmedSeconds": t + 0.02,
        }
    return lines([{"session": header}, *events, {"end": len(events)}])


def stream(
    root: Path, split: str, day: int, *, camera: Record | None = None, gap: bool = False
) -> Path:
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
                    "presentationValue": i + int(gap and i > 0),
                    "presentationTimescale": 30,
                    "hostSeconds": (i + int(gap and i > 0)) / 30,
                    "pixelFormat": 875704438,
                    "planes": planes,
                    "effects": {},
                    "attachments": {},
                    "sha256": hashlib.sha256(pixels).hexdigest(),
                }
            }
        )
    body = lines(frames)
    metadata = json.dumps(
        {
            "version": 1,
            "sessionID": session,
            "synthetic": False,
            "hostClock": True,
            "started": f"2026-01-0{day}T00:00:00Z",
            "plannedTargets": 4,
            "gaps": int(gap),
            "mode": {
                "cameraKey": KEY,
                "configuration": "720p",
                "width": 2,
                "height": 2,
                "pixelFormat": 875704438,
                "effects": {},
                "zoom": "fixed",
            },
            **(camera or {}),
        }
    ).encode()
    (directory / "camera.json").write_bytes(metadata)
    end = {
        "frames": len(frames),
        "bytes": len(frames) * 6,
        "dropped": 0,
        "sessionID": session,
        "targetsSHA256": target,
        "indexSHA256": hashlib.sha256(
            body + metadata + f"{session}\n{target}\n".encode()
        ).hexdigest(),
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
                    "camera_key": KEY,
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
                "camera": KEY,
                "index": i,
                "pts": i,
                "scale": 30,
                "irises": {"phase": "open", "right": eye, "left": eye},
            }
        )


@pytest.mark.parametrize("split", ["test", "validation", "auxiliary_only", "train", "evaluator"])
def test_gaze_check_split(split: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    catalog = stream(tmp_path / "data", split, 1)
    args = argparse.Namespace(
        command="check", catalog=catalog, host=Path(__file__), settle=0.3, timing_margin_ms=0
    )
    if split in ("train", "evaluator"):
        monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
        assert gaze.dispatch(args)["eligible"] == 4
    else:
        monkeypatch.setattr(gaze, "player", lambda *_: pytest.fail("detector started"))
        with pytest.raises(ValueError, match="train or evaluator"):
            gaze.dispatch(args)


@pytest.mark.parametrize("split", ["train", "evaluator"])
def test_gaze_requires_physical_sessions(
    split: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
):
    root = tmp_path / "data"
    train = stream(root, "train", 1, camera={"synthetic": split == "train"})
    held = stream(root, "evaluator", 2, camera={"synthetic": split == "evaluator"})
    args = argparse.Namespace(
        command="check",
        catalog=train if split == "train" else held,
        host=Path(__file__),
        geometry_mm=None,
        settle=0.3,
        timing_margin_ms=0,
    )
    monkeypatch.setattr(gaze, "player", lambda *_: pytest.fail("detector started"))
    with pytest.raises(ValueError, match="physical"):
        gaze.dispatch(args)
    with pytest.raises(ValueError, match="physical"):
        gaze.score(train, held, args)


@pytest.mark.parametrize("camera", [{"distanceMM": 800}, {}])
def test_pixel_score_distance(camera: Record, tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    train = stream(root, "train", 1, camera={"distanceMM": 500})
    held = stream(root, "evaluator", 2, camera=camera)
    args = argparse.Namespace(
        split="evaluator",
        train=train,
        distance_mm=camera.get("distanceMM"),
        geometry_mm=None,
        host=None,
        settle=0.3,
        timing_margin_ms=0,
    )
    monkeypatch.setattr(gaze, "player", lambda *_: pytest.fail("detector started"))
    with pytest.raises(ValueError, match="recorded distance"):
        gaze.score(train, held, args)
    with pytest.raises(ValueError, match="recorded distance"):
        gaze.validate_capture(args)


def test_catalog_to_score(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    first = stream(root, "train", 1)
    second = stream(root, "evaluator", 2)
    monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
    args = argparse.Namespace(
        host=None, settle=0.3, timing_margin_ms=0, geometry_mm=[400, 200, 500, 0, 0, 64]
    )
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

    from datetime import date

    class Day(date):
        @classmethod
        def today(cls, /):
            return cls(2026, 1, 1)

    monkeypatch.setattr(gaze_capture, "date", Day)

    def capture(folder, camera, mode, plan, day):
        assert day == Day.today()
        seconds, count = plan.seconds, plan.count
        assert (camera, mode, seconds, count) == ("device-id", "1280x720", 1, 4)
        stream(folder, "train", 1)

    monkeypatch.setattr(gaze_capture, "capture", capture)
    path = gaze_capture.record("train", "device-id", "1280x720", gaze_capture.Plan(1, 4))
    assert "device-id" not in path.read_text()
    assert gaze_capture.check_session(path).stream.camera == KEY
    assert path.stat().st_mode & 0o077 == 0
    with pytest.raises(ValueError, match="invalid recording format"):
        gaze_capture.record("train", "device-id", "unknown", gaze_capture.Plan(1, 4))


def test_no_hard_links(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    import errno
    from datetime import date

    from eyelevel_data import gaze_capture

    folder = tmp_path / "data/gaze/attempt"
    folder.mkdir(parents=True)
    day = date.today()
    entry = {"day": day.isoformat(), "split": "train"}

    def unsupported(*_args: object):
        raise OSError(errno.ENOTSUP, "no hard links")

    monkeypatch.setattr(gaze_capture.os, "link", unsupported)
    path = gaze_capture.publish(folder, day, entry)
    with pytest.raises(FileExistsError):
        gaze_capture.publish(folder, day, {**entry, "path": "other"})
    assert json.loads(path.read_bytes()) == [entry]
    assert list(folder.iterdir()) == [path]


def test_missing_recording_volume(tmp_path: Path):
    from eyelevel_data.gaze_capture import recording_data

    with pytest.raises(FileNotFoundError):
        recording_data(tmp_path / "absent")
    with pytest.raises(ValueError, match="absolute mount path"):
        recording_data(Path("card"))
    alias = tmp_path / "alias"
    alias.symlink_to(tmp_path)
    with pytest.raises(ValueError, match="without links"):
        recording_data(alias)
    assert not (tmp_path / "Eyelevel").exists()


def test_moved_camera_and_catalog_tamper(tmp_path: Path):
    from eyelevel_data.gaze_capture import check_session

    path = stream(tmp_path / "data", "train", 1)
    folder = (path.parent / "cam").rename(path.parent / "moved")
    entry = json.loads(path.read_text())[0]
    entry["path"] = "moved"
    path.write_text(json.dumps([entry]))
    source = check_session(path)
    assert source.stream.camera == KEY
    assert next(source.read()).labels["camera"]["mode"]["cameraKey"] == KEY
    path.write_text(json.dumps([{**entry, "day": "2026-01-02"}]))
    with pytest.raises(ValueError, match="catalog"):
        check_session(path)
    path.write_text(json.dumps([entry]))
    with (folder / "camera.json").open("ab") as file:
        file.write(b" ")
    with pytest.raises(ValueError, match="index checksum"):
        check_session(path)


def test_screen_target(tmp_path: Path):
    from dataclasses import replace

    from eyelevel_data.camera import screen_point
    from eyelevel_data.gaze_capture import check_session

    source = check_session(stream(tmp_path / "data", "train", 1))
    assert source.targets is not None
    source.targets.display["topInsetPoints"] = 50
    corners = [200, 5, 0, -200, 5, 0, 200, 205, 0]
    measured = replace(source, metadata={"screenCornersMM": corners})
    first = next(gaze.fixations(measured, 0.3))
    assert first.camera_mm == pytest.approx((180, 34, 0))
    with pytest.raises(ValueError, match="perpendicular"):
        screen_point([0] * 9, 0.5, 0.5)


@pytest.mark.parametrize(
    "fault", ["legacy", "clock", "missing", "zero", "overlap", "early", "late"]
)
def test_invalid_presentation(tmp_path: Path, fault: str):
    from eyelevel_data.targets import targets

    folder = tmp_path / "data"
    folder.mkdir()
    session = str(uuid4()).upper()
    rows = [json.loads(line) for line in target_log(session).splitlines()]
    start, stop = rows[1]["event"], rows[2]["event"]
    match fault:
        case "legacy":
            del rows[0]["session"]["timingSource"]
        case "clock":
            rows[0]["session"]["captureTimestampsOnHostClock"] = False
        case "missing":
            del start["timing"]
        case "zero":
            start["timing"]["presentedSeconds"] = 0
        case "overlap":
            start["timing"]["confirmedSeconds"] = 1.01
        case "early":
            stop["hostSeconds"] = 0.005
        case "late":
            start["timing"]["confirmedSeconds"] = 2.001
    raw = lines(rows)
    (folder / "targets.jsonl").write_bytes(raw)
    end = {"sessionID": session, "targetsSHA256": hashlib.sha256(raw).hexdigest()}
    with pytest.raises(ValueError, match=r"clock|timestamp|presentation|overlapping|interval"):
        targets(folder, end, 0, 7, 7)


def test_display_delay_and_key_cutoff(tmp_path: Path):
    from eyelevel_data.gaze_capture import check_session

    path = stream(tmp_path / "data", "train", 1)
    source = check_session(path)
    log = source.targets
    assert log
    assert log.shown(0.005) is None
    assert log.shown(0.01) == log.shown(1.005) == log.events[0]["target"]
    assert log.shown(1.01) is None
    assert log.timing_report()["request_max_ms"] == pytest.approx(10)
    frames = [f.frame.index for f in gaze.fixations(source, 0.3) if f.target_index == 0]
    assert frames == list(range(10, 30))
    guarded = [f.frame.index for f in gaze.fixations(source, 0.3, 0.05) if f.target_index == 0]
    assert guarded == list(range(11, 29))
    with pytest.raises(ValueError, match="margin"):
        list(gaze.fixations(source, 0.3, -0.1))


def test_first_interval_gap(tmp_path: Path):
    from eyelevel_data.gaze_capture import check_session

    catalog = stream(tmp_path / "data", "train", 1, gap=True)
    with pytest.raises(ValueError, match="capture time gap"):
        check_session(catalog)


def test_competing_splits(tmp_path: Path):
    from concurrent.futures import ThreadPoolExecutor
    from datetime import date
    from threading import Barrier

    from eyelevel_data.gaze_capture import check_day, publish

    base = tmp_path / "data/gaze"
    day = date.today()
    ready = Barrier(2)

    def publish_split(split: str):
        folder = base / split
        folder.mkdir(parents=True)
        check_day(base, day, split)
        ready.wait(timeout=5)
        try:
            return publish(folder, day, {"day": day.isoformat(), "split": split})
        except ValueError as error:
            if "already belongs to" not in str(error):
                raise
            return None

    with ThreadPoolExecutor(max_workers=2) as pool:
        results = list(pool.map(publish_split, ("train", "evaluator")))
    assert results.count(None) == 1
    assert len(list(base.rglob("catalog.json"))) == 1


def test_validate_placement():
    from eyelevel_data.camera import validate_placement

    pose = {"source": "planned", "x": -150, "y": 0, "z": 0, "yaw": 15, "pitch": 0, "roll": 0}
    validate_placement({"position": "left", "placement": pose})
    with pytest.raises(ValueError, match=r"camera placement|finite number"):
        validate_placement({"placement": pose})
    for change in ({"x": 5001}, {"roll": -181}, {"yaw": 90}, {"source": "auto"}, {"pitch": True}):
        with pytest.raises(ValueError, match=r"camera placement|finite number"):
            validate_placement({"position": "left", "placement": {**pose, **change}})
