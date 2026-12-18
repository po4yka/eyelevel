"""Make one private, independently verifiable catalog per recording attempt."""

import fcntl
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from datetime import date
from pathlib import Path
from uuid import uuid4

from .core import Source
from .files import Record, child, document, local
from .recorder import _scan, recordings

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


@dataclass(frozen=True)
class Plan:
    seconds: int
    count: int
    profile: Path | None = None
    zoom: str | None = None
    lighting: str | None = None
    distance: float | None = None
    corners: list[float] | None = None
    scenario: Record | None = None

    def task(self) -> list[str]:
        if not self.scenario:
            return ["--targets", str(self.count)]
        return scenario_options(self.scenario, "--scenario")

    def options(self) -> list[str]:
        values = []
        if self.corners:
            values.extend(["--screen-corners-mm", ",".join(map(str, self.corners))])
        if self.profile:
            if not self.zoom or self.zoom == "unknown":
                raise ValueError("confirm --zoom-setting for this camera profile")
            values.extend(["--camera-profile", str(local(self.profile))])
        for name, value in (
            ("--zoom-setting", self.zoom),
            ("--lighting", self.lighting),
            ("--distance-mm", self.distance),
        ):
            if value is not None:
                values.extend([name, str(value)])
        return values


def scenario_options(plan: Record, flag: str) -> list[str]:
    return [
        flag,
        plan["name"],
        "--split",
        plan["split"],
        "--seed",
        str(plan["seed"]),
        "--rounds",
        str(plan["rounds"]),
    ] + (
        ["--repeat-steps", ",".join(map(str, plan["sourceSteps"]))] if "sourceSteps" in plan else []
    )


def capture(folder: Path, camera: str, mode: str, plan: Plan) -> None:
    seconds, count = plan.seconds, plan.count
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
        *plan.task(),
        "--camera",
        camera,
        "--format",
        mode,
        *plan.options(),
    ]
    subprocess.run(cmd, check=True)
    lines = log.read_text().splitlines()
    if not lines or lines[-1] != "PASS":
        raise ValueError(f"capture or pixel verification failed, see {log}")


def check_day(base: Path, day: date, split: str) -> None:
    for catalog in base.rglob("catalog.json"):
        for entry in document(child(base, str(catalog.relative_to(base)))):
            if date.fromisoformat(entry["day"]) == day and entry["split"] != split:
                raise ValueError(f"{day} already belongs to {entry['split']}. Use a different day.")


def record(split: str, camera: str | None, mode: str, plan: Plan) -> Path:
    data = child(ROOT, "data")
    data.mkdir(mode=0o700, exist_ok=True)
    base = child(local(data), "gaze")
    preflight(base.parent, mode, plan.seconds)
    base.mkdir(mode=0o700, exist_ok=True)
    day = date.today()
    check_day(base, day, split)
    if camera is None:
        camera = choose_camera(base)
    folder = child(base, f"{day}-{split}-{uuid4().hex[:8]}")
    folder.mkdir(mode=0o700)
    guide = (
        "Follow the instructions on screen." if plan.scenario else "Hold, then press the gap arrow."
    )
    print(f"Recording in {folder}. {guide}", flush=True)
    capture(folder, camera, mode, plan)
    if day != date.today():
        raise ValueError("session crossed midnight, repeat on one local day")
    paths = list(folder.glob("*/*/index.jsonl"))
    if len(paths) != 1:
        raise ValueError("expected one camera stream")
    end, log = _scan(paths[0].parent)
    if not log or log.display.get("scenario") != plan.scenario:
        raise ValueError("wrong recording scenario")
    metadata = end.get("camera")
    if not metadata or metadata["synthetic"]:
        raise ValueError("expected physical camera metadata from the current recorder")
    key = hashlib.sha256(camera.encode()).hexdigest()
    if metadata["mode"]["cameraKey"] != key or metadata["plannedTargets"] != plan.count:
        raise ValueError("wrong camera or target plan")
    if plan.profile and metadata.get("profile") != local(plan.profile).read_bytes().decode():
        raise ValueError("wrong camera profile")
    entry = {
        "path": str(paths[0].parent.relative_to(folder)),
        "day": day.isoformat(),
        "split": split,
        "fps": 30,
        "camera_key": key,
        "mode": metadata["mode"]["configuration"],
        "planned_targets": plan.count,
    }
    if plan.scenario:
        entry["intent"] = plan.scenario["name"]
    return publish(folder, day, entry)


def publish(folder: Path, day: date, entry: Record) -> Path:
    catalog = child(folder, "catalog.json")
    base = folder.parent
    # GuidedCatalog locks the same directory. No lock is held during capture.
    descriptor = os.open(base, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        check_day(base, day, entry["split"])
        if day != date.today() or entry["day"] != day.isoformat():
            raise ValueError("session crossed midnight, repeat on one local day")
        with tempfile.NamedTemporaryFile(dir=folder, mode="w") as output:
            json.dump([entry], output)
            output.flush()
            os.fsync(output.fileno())
            os.link(output.name, catalog)
    finally:
        os.close(descriptor)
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
    metadata = source.metadata or {}
    if metadata.get("gaps") or metadata.get("changes"):
        raise ValueError("capture time gap or mode change, repeat this session")
    if not source.targets or not source.targets.display["captureTimestampsOnHostClock"]:
        raise ValueError("expected fixation events on the camera clock")
    return source
