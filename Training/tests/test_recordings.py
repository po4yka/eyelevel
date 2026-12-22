import hashlib
import json
from fractions import Fraction
from pathlib import Path
from uuid import uuid4

import pytest

from eyelevel_data import recordings, windows
from eyelevel_data.files import Record

SESSION = str(uuid4()).upper()


def line(record: Record) -> bytes:
    return json.dumps(record).encode() + b"\n"


def write_stream(
    folder: Path,
    *,
    fmt: bytes = b"420v",
    drop: bool = False,
    target: str = "none",
    session: str = SESSION,
) -> Record:
    folder.mkdir(parents=True)
    width = 2 if fmt.startswith(b"x") else 1
    pixels = bytes(range(6 * width))
    lines = b""
    for i in range(4):
        if i == 2 and drop:
            lines += line(
                {"dropped": {"presentationValue": 3, "presentationTimescale": 60, "reason": "late"}}
            )
        offset = i * len(pixels)
        planes = [
            {
                "width": w,
                "height": w,
                "bytesPerRow": 2 * width,
                "offset": offset + start * width,
                "rawLength": length * width,
                "storedLength": length * width,
            }
            for w, start, length in [(2, 0, 4), (1, 4, 2)]
        ]
        frame = {
            "index": i,
            "presentationValue": i,
            "presentationTimescale": 30,
            "hostSeconds": 10 + i / 30,
            "pixelFormat": int.from_bytes(fmt, "big"),
            "effects": {},
            "attachments": {},
            "planes": planes,
            "sha256": hashlib.sha256(pixels).hexdigest(),
        }
        lines += line({"frame": frame})
    end = {
        "frames": 4,
        "dropped": int(drop),
        "sessionID": session,
        "bytes": len(pixels) * 4,
        "targetsSHA256": target,
        "indexSHA256": hashlib.sha256(lines + f"{session}\n{target}\n".encode()).hexdigest(),
    }
    (folder / "frames.bin").write_bytes(pixels * 4)
    (folder / "index.jsonl").write_bytes(lines + line({"end": end}))
    return end


def catalog(root: Path, folder: str = "cam") -> Path:
    path = root / "catalog.json"
    path.write_text(
        json.dumps([{"path": folder, "day": "2026-01-01", "split": "train", "fps": 30}])
    )
    return path


@pytest.mark.parametrize("fmt", [b"420v", b"420f", b"x420", b"xf20"])
def test_drop_and_planes(tmp_path: Path, fmt: bytes):
    root = tmp_path / "data"
    write_stream(root / "cam", fmt=fmt, drop=True)
    frames = list(recordings(catalog(root)).frames("train"))
    assert frames[2].drops == ((Fraction(3, 60), "late"),)
    assert [w.anchor.index for w in windows(frames, 2)] == [1, 3]
    y, uv = frames[0].planes
    assert y.shape == (2, 2)
    assert uv.shape == (1, 1, 2)
    assert y.tobytes() + uv.tobytes() == bytes(range(12 if fmt.startswith(b"x") else 6))


def test_effect_change_starts_window(tmp_path: Path):
    root = tmp_path / "data"
    folder = root / "cam"
    end = write_stream(folder)
    index = folder / "index.jsonl"
    frames = [json.loads(row) for row in index.read_bytes().splitlines()[:-1]]
    for i, row in enumerate(frames):
        row["frame"]["effects"] = {"portrait": i >= 2}
    body = b"".join(map(line, frames))
    end["indexSHA256"] = hashlib.sha256(body + f"{SESSION}\nnone\n".encode()).hexdigest()
    index.write_bytes(body + line({"end": end}))

    samples = list(recordings(catalog(root)).frames("train"))
    assert [f.reset for f in samples] == [True, False, True, False]
    assert samples[2].delta == Fraction(1, 30)
    assert [w.anchor.index for w in windows(samples, 2)] == [1, 3]


def test_screen_is_not_a_camera(tmp_path: Path):
    from test_gaze_pipeline import stream

    root = stream(tmp_path / "data", "train", 1).parent
    camera = (root / "cam").rename(root / "display")
    screen = camera / "display"
    metadata = camera / "camera.json"
    info = json.loads(metadata.read_bytes())
    display_end = write_stream(screen, session=info["sessionID"])
    info["screen"] = {"pixels": [2, 2], "indexSHA256": display_end["indexSHA256"]}
    metadata.write_text(json.dumps(info))
    index = camera / "index.jsonl"
    *rows, last = index.read_bytes().splitlines(keepends=True)
    end = json.loads(last)["end"]
    suffix = f"{end['sessionID']}\n{end['targetsSHA256']}\n".encode()
    body = b"".join(rows)
    end["indexSHA256"] = hashlib.sha256(body + metadata.read_bytes() + suffix).hexdigest()
    index.write_bytes(body + line({"end": end}))

    # A camera can have the same name as its display directory.
    data = recordings(catalog(root, "display"))
    assert len(data.sources) == 1
    assert len(list(data.frames("train"))) == 211
    with pytest.raises(ValueError, match="display stream"):
        recordings(catalog(root, "display/display"))
    screen.rename(camera / "renamed")
    with pytest.raises(ValueError, match="display stream"):
        recordings(catalog(root, "display/renamed"))
    (camera / "renamed").rename(tmp_path / "data" / "Display")
    with pytest.raises(ValueError, match="display stream"):
        recordings(catalog(tmp_path / "data", "Display"))


def test_sequential_camera_sessions(tmp_path: Path):
    root = tmp_path / "data"
    entries = []
    expected = []
    for i, camera in enumerate(("built-in", "iphone", "built-in")):
        session = str(uuid4()).upper()
        folder = f"take-{i}/{camera}"
        write_stream(root / folder, session=session)
        entries.append({"path": folder, "day": "2026-01-01", "split": "train", "fps": 30})
        expected.append((session, camera))
    path = root / "catalog.json"
    path.write_text(json.dumps(entries))
    samples = list(windows(recordings(path).frames("train"), 4))
    assert [(w.anchor.stream.session, w.anchor.stream.camera) for w in samples] == expected
    for sample in samples:
        assert all(frame.stream == sample.anchor.stream for frame in sample.frames)


def test_group(tmp_path: Path):
    root = tmp_path / "data"
    ends = [write_stream(root / "rig" / key) for key in "abc"]
    path = root / "rig" / "session.json"
    path.write_text(json.dumps({"sessionID": SESSION, "streams": ends}))
    source = catalog(root, "rig")
    data = recordings(source)
    assert [w.anchor.stream.camera for w in windows(data.frames("train"), 4)] == list("abc")
    assert len(list(data.frames("train", camera="a"))) == 4
    ends[0]["bytes"] = 1000
    path.write_text(json.dumps({"sessionID": SESSION, "streams": ends}))
    with pytest.raises(ValueError, match="inconsistent"):
        recordings(source)


def test_split_leak(tmp_path: Path):
    root = tmp_path / "data"
    write_stream(root / "cam")
    write_stream(root / "other")
    path = catalog(root)
    entry = json.loads(path.read_text())[0]
    path.write_text(json.dumps([entry, dict(entry, path="other", split="test")]))
    with pytest.raises(ValueError, match="session"):
        recordings(path)


@pytest.mark.parametrize("part", ["pixels", "metadata", "truncated", "end", "offset", "scale"])
def test_invalid_stream(tmp_path: Path, part: str):
    root = tmp_path / "data"
    folder = root / "cam"
    write_stream(folder)
    path = folder / "index.jsonl"
    raw = path.read_bytes()
    if part == "pixels":
        (folder / "frames.bin").write_bytes(bytes(24))
    else:
        changes = {
            "metadata": raw.replace(b'"effects": {}', b'"effects": {"x": true}'),
            "truncated": raw[:-1],
            "end": raw + line({"end": {}}),
            "offset": raw.replace(b'"offset": 0', b'"offset": 1'),
            "scale": raw.replace(b'"presentationTimescale": 30', b'"presentationTimescale": 0'),
        }
        path.write_bytes(changes[part])
    errors = {
        "pixels": "frame 0 checksum",
        "metadata": "index checksum",
        "truncated": "incomplete",
        "end": "after end",
        "offset": "plane layout",
        "scale": "invalid timestamp",
    }
    with pytest.raises(ValueError, match=errors[part]):
        list(recordings(catalog(root)).frames("train"))


@pytest.mark.parametrize("style", [None, "arrow-v1", "invalid"])
def test_targets(tmp_path: Path, style: str | None):
    root = tmp_path / "data"
    header = {
        "sessionID": SESSION,
        "timingSource": "metal-presented-time-v1",
        "captureTimestampsOnHostClock": True,
        "displayName": "Display",
        "widthMillimeters": 100,
        "heightMillimeters": 90,
        "widthPoints": 10,
        "heightPoints": 10,
        "widthPixels": 10,
        "heightPixels": 10,
        "symbolPoints": 1,
        "topInsetPoints": 0,
    }
    if style is not None:
        header["symbolStyle"] = style
    target = {"index": 0, "x": 0.5, "y": 0.5, "orientation": "left"}
    start: Record = {"kind": "shown", "target": target}
    stop: Record = {"kind": "answered", "target": target, "answer": "right"}
    start.update(
        hostSeconds=0,
        timing={"requestedSeconds": 0.001, "presentedSeconds": 0.01, "confirmedSeconds": 0.025},
    )
    stop.update(
        hostSeconds=0.055,
        timing={"requestedSeconds": 0.056, "presentedSeconds": 0.06, "confirmedSeconds": 0.07},
    )
    raw = (
        line({"session": header})
        + line({"event": start})
        + line({"event": stop})
        + line({"end": 2})
    )
    write_stream(root / "cam", target=hashlib.sha256(raw).hexdigest())
    path = root / "targets.jsonl"
    path.write_bytes(raw)
    if style == "invalid":
        with pytest.raises(ValueError, match="unknown fixation symbol"):
            recordings(catalog(root))
        return
    data = recordings(catalog(root))
    frames = list(data.frames("train"))
    assert [f.labels["shown_at_pts"] for f in frames] == [None, target, None, None]
    assert "answer" not in frames[1].labels["shown_at_pts"]
    log = data.sources[0].targets
    assert log
    assert log.events[1]["answer"] == "right"
    path.write_bytes(raw.replace(b"right", b"left"))
    with pytest.raises(ValueError, match="checksum"):
        recordings(catalog(root))


def test_compressed_plane():
    from io import BytesIO

    from eyelevel_data.planes import decode, validate

    # macOS Compression output for the ascending byte sequence below.
    raw = bytes(range(16)) * 64
    packed = bytes.fromhex(
        "6276786e0004000028000000e000000102030405060708090a0b0c0d0e0f"
        "3810f0fff0fff0fff0a6e30d0e0f060000000000000062767824"
    )
    plane = {
        "offset": 0,
        "storedLength": len(packed),
        "rawLength": len(raw),
        "width": 32,
        "height": 32,
        "bytesPerRow": 32,
    }
    chroma = bytes(range(256)) * 2
    color = {
        "offset": len(packed),
        "storedLength": len(chroma),
        "rawLength": len(chroma),
        "width": 16,
        "height": 16,
        "bytesPerRow": 32,
    }
    entry = {
        "index": 0,
        "pixelFormat": int.from_bytes(b"420v", "big"),
        "planes": [plane, color],
        "sha256": hashlib.sha256(raw + chroma).hexdigest(),
    }
    frame = packed + chroma
    assert validate(entry, 0, len(frame)) == len(frame)
    y, cbcr = decode(BytesIO(frame), entry)
    assert y.tobytes() == raw
    assert cbcr.tobytes() == chroma
    with pytest.raises(ValueError, match="frame 0 checksum mismatch"):
        decode(BytesIO(frame[:-1] + b"\x00"), entry)
    with pytest.raises(ValueError, match="LZFSE"):
        decode(BytesIO(b"bad!" + frame[4:]), entry)
    plane["rawLength"] -= 1
    with pytest.raises(ValueError, match="LZFSE"):
        decode(BytesIO(frame), entry)


def test_day_leak(tmp_path: Path):
    root = tmp_path / "data"
    write_stream(root / "cam")
    session = str(uuid4()).upper()
    write_stream(root / "two", session=session)
    path = catalog(root)
    entry = json.loads(path.read_text())[0]
    other = dict(entry, path="two", split="validation")
    path.write_text(json.dumps([entry, other]))
    with pytest.raises(ValueError, match="day shared"):
        recordings(path)
    other["day"] = "2026-01-02"
    path.write_text(json.dumps([entry, other]))
    assert {f.stream.session for f in recordings(path).frames("validation")} == {session}
