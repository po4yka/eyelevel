import hashlib
import json
from pathlib import Path

import pytest

from eyelevel_data.recovery import recover


def test_interrupted_prefix(tmp_path: Path):
    folder = tmp_path / "data"
    folder.mkdir()
    pixels = bytes(range(6))
    session = "8A0EA0E6-E73B-47E2-9D49-F012DEF9C380"
    planes = [
        {
            "width": w,
            "height": w,
            "bytesPerRow": 2,
            "offset": start,
            "storedLength": size,
            "rawLength": size,
        }
        for w, start, size in [(2, 0, 4), (1, 4, 2)]
    ]
    frame = {
        "index": 0,
        "presentationValue": 0,
        "presentationTimescale": 30,
        "hostSeconds": 0,
        "pixelFormat": 875704438,
        "planes": planes,
        "effects": {},
        "attachments": {},
        "sha256": hashlib.sha256(pixels).hexdigest(),
    }
    body = json.dumps({"frame": frame}).encode() + b"\n"
    point = {
        "frames": 1,
        "bytes": 6,
        "dropped": 0,
        "sessionID": session,
        "targetsSHA256": "incomplete",
        "indexSHA256": hashlib.sha256(body + f"{session}\nincomplete\n".encode()).hexdigest(),
    }
    marker = folder / "prefix-1.json"
    marker.write_text(json.dumps(point))
    index = folder / "index.jsonl"
    index.write_bytes(body + b'{"frame":')
    data = folder / "frames.bin"
    data.write_bytes(pixels + b"partial")
    [(entry, (y, uv))] = list(recover(marker))
    assert entry == frame
    assert y.tobytes() + uv.tobytes() == pixels
    assert index.read_bytes() == body + b'{"frame":'
    data.write_bytes(bytes(6))
    with pytest.raises(ValueError, match="checksum mismatch"):
        list(recover(marker))
    data.write_bytes(pixels[:-1])
    with pytest.raises(ValueError, match="truncated recording"):
        list(recover(marker))
    data.write_bytes(pixels)
    index.write_bytes(body.replace(b'"hostSeconds": 0', b'"hostSeconds": 1'))
    with pytest.raises(ValueError, match="recovery checksum"):
        list(recover(marker))
