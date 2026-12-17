"""Make one private, independently verifiable catalog per recording attempt."""

import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from datetime import date
from pathlib import Path
from uuid import uuid4

from .core import Source
from .files import child, document, local
from .recorder import recordings

ROOT = Path(__file__).resolve().parents[2]
APP = Path("/Applications/Eyelevel.app")
HOST = ROOT / ".build/DerivedData/Build/Products/Debug/Eyelevel.app/Contents/MacOS/Eyelevel"


def preflight(folder: Path, mode: str, seconds: int) -> int:
    match = re.fullmatch(r"(1280x720|1920x1080)(?::[0-9]+)?", mode)
    if not match or not 1 <= seconds <= 86400:
        raise ValueError("invalid recording format or duration")
    width, height = map(int, match[1].split("x"))
    # Raw 8-bit 4:2:0 plus space for indexes and the local system.
    required = width * height * 3 // 2 * 30 * seconds + 2**30
    if shutil.disk_usage(local(folder)).free < required:
        raise ValueError(f"insufficient disk space: reserve {required} bytes")
    return required


def choose_camera(folder: Path) -> str:
    with tempfile.TemporaryDirectory(dir=folder) as temp:
        listing = Path(temp) / "devices.log"
        subprocess.run(
            [
                "/usr/bin/open",
                "-n",
                "-W",
                "--stdout",
                str(listing),
                "-a",
                str(APP),
                "--args",
                "--list-cameras",
            ],
            check=True,
        )
        choices = re.findall(r'^(.+) --camera "(.+)"$', listing.read_text(), re.MULTILINE)
    choices = [(name, uid) for name, uid in choices if "virtual" not in name.casefold()]
    if not choices:
        raise ValueError("no camera found, check Camera permission for Eyelevel")
    for index, (name, _) in enumerate(choices, 1):
        print(f"{index}. {name}")
    selected = int(input("Select a physical camera number to start recording: "))
    if not 1 <= selected <= len(choices):
        raise ValueError("unknown camera")
    return choices[selected - 1][1]


def capture(folder: Path, camera: str, mode: str, seconds: int, count: int) -> str:
    if not 1 <= count <= 10000 or not camera or camera.startswith("--"):
        raise ValueError("invalid camera or target count")
    log = child(folder, "capture.log")
    log.touch(mode=0o600, exist_ok=False)
    cmd = [
        "/usr/bin/open",
        "-n",
        "-W",
        "--stdout",
        str(log),
        "-a",
        str(APP),
        "--args",
        "--record",
        str(folder),
        str(seconds),
        "--targets",
        str(count),
        "--camera",
        camera,
        "--format",
        mode,
    ]
    subprocess.run(cmd, check=True)
    lines = log.read_text().splitlines()
    if not lines or lines[-1] != "PASS":
        raise ValueError(f"capture or pixel verification failed, see {log}")
    for line in lines:
        if line.startswith("active "):
            return line
    raise ValueError(f"missing active camera format, see {log}")


def record(split: str, camera: str | None, mode: str, seconds: int, count: int) -> Path:
    data = child(ROOT, "data")
    data.mkdir(mode=0o700, exist_ok=True)
    base = child(local(data), "gaze")
    preflight(base.parent, mode, seconds)
    base.mkdir(mode=0o700, exist_ok=True)
    if camera is None:
        camera = choose_camera(base)
    day = date.today()
    folder = child(base, f"{day}-{split}-{uuid4().hex[:8]}")
    folder.mkdir(mode=0o700)
    print(f"Recording in {folder}. Look at the ring, hold, then press the gap arrow.", flush=True)
    active = capture(folder, camera, mode, seconds, count)
    if day != date.today():
        raise ValueError("session crossed midnight, repeat on one local day")
    paths = list(folder.glob("*/*/index.jsonl"))
    if len(paths) != 1:
        raise ValueError("expected one camera stream")
    entry = {
        "path": str(paths[0].parent.relative_to(folder)),
        "day": day.isoformat(),
        "split": split,
        "fps": 30,
        "camera_key": hashlib.sha256(camera.encode()).hexdigest(),
        "mode": active,
        "planned_targets": count,
    }
    catalog = child(folder, "catalog.json")
    with catalog.open("x") as output:
        os.fchmod(output.fileno(), 0o600)
        json.dump([entry], output)
    return catalog


def check_pair(train: Path, evaluation: Path) -> None:
    catalogs = [document(local(path)) for path in (train, evaluation)]
    if any(not isinstance(c, list) or len(c) != 1 for c in catalogs):
        raise ValueError("expected one session per catalog")
    first, second = (c[0] for c in catalogs)
    if first["split"] != "train" or second["split"] != "evaluator":
        raise ValueError("expected a calibration catalog and then an evaluation catalog")
    if any(first[k] != second[k] for k in ("camera_key", "mode")):
        raise ValueError("camera selector or active format mismatch")


def check_session(path: Path) -> Source:
    dataset = recordings(path)
    if len(dataset.sources) != 1:
        raise ValueError("expected one single-camera session per catalog")
    source = dataset.sources[0]
    if source.dropped:
        raise ValueError(f"capture dropped {source.dropped} frames, repeat this session")
    if not source.targets or not source.targets.display["captureTimestampsOnHostClock"]:
        raise ValueError("expected fixation events on the camera clock")
    return source
