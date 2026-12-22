"""Make one private, independently verifiable catalog per recording attempt."""

import errno
import fcntl
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import tempfile
from collections.abc import Iterator
from dataclasses import dataclass, field
from datetime import date, datetime
from pathlib import Path
from uuid import UUID, uuid4

from .camera import screen_point, validate_placement
from .core import Source
from .files import Record, child, document, local
from .recorder import CATALOG_SPLITS, _scan, recordings

ROOT = Path(__file__).resolve().parents[2]
APP = Path("/Applications/Eyelevel.app")
HOST = ROOT / ".build/DerivedData/Build/Products/Debug/Eyelevel.app/Contents/MacOS/Eyelevel"


@dataclass(frozen=True)
class Sources:
    screen: bool = False
    system_audio: bool = False
    microphone: bool = False

    def budget(self, seconds: int) -> int:
        display = (seconds + 15) * 30 * 1280 * 1280 * 3 // 2 if self.screen else 0
        return display + seconds * 48000 * 8 * (self.system_audio + self.microphone)

    def flags(self) -> list[str]:
        return [
            flag
            for flag, enabled in (
                ("--record-screen", self.screen),
                ("--system-audio", self.system_audio),
                ("--microphone", self.microphone),
            )
            if enabled
        ]

    def check(self, metadata: Record) -> None:
        audio = [track["source"] for track in metadata.get("audio", [])]
        expected = (["system"] if self.system_audio else []) + (
            ["microphone"] if self.microphone else []
        )
        if self.screen != ("screen" in metadata) or sorted(audio) != sorted(expected):
            raise ValueError("wrong screen or audio selection")


def preflight(folder: Path, mode: str, seconds: int, sources: Sources = Sources()) -> int:
    match = re.fullmatch(r"(1280x720|1920x1080)(?::[0-9]+)?", mode)
    if not match or not 1 <= seconds <= 86400:
        raise ValueError("invalid recording format or duration")
    width, height = map(int, match[1].split("x"))
    # Raw 8-bit 4:2:0 plus space for indexes and the local system.
    required = width * height * 3 // 2 * 30 * seconds + 2**30 + sources.budget(seconds)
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


_PLACEMENT_AXES = ("x", "y", "z", "yaw", "pitch", "roll")


def camera_placement(argument: str) -> Record:
    source, *components = argument.split(",")
    if len(components) != len(_PLACEMENT_AXES):
        raise ValueError("expected camera placement source, x, y, z, yaw, pitch and roll")
    return {"source": source, **dict(zip(_PLACEMENT_AXES, map(float, components), strict=True))}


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
    position: str | None = None
    placement: Record | None = None
    collection: UUID | None = None
    sources: Sources = Sources()
    profile_digest: str | None = field(init=False, default=None)

    def __post_init__(self):
        for value in (self.position, self.lighting, self.zoom):
            if value is not None and (
                not value.strip() or len(value.encode()) > 128 or value.startswith("--")
            ):
                raise ValueError("invalid recording label")
        if self.placement is not None:
            validate_placement({"position": self.position, "placement": self.placement})
        if self.distance is not None and (not math.isfinite(self.distance) or self.distance <= 0):
            raise ValueError("invalid distance")
        if self.corners is not None:
            screen_point(self.corners, 0, 0)
        if self.profile:
            if not self.zoom or self.zoom == "unknown":
                raise ValueError("confirm --zoom-setting for this camera profile")
            path = local(self.profile)
            if not path.is_file():
                raise ValueError("expected a camera profile file")
            with path.open("rb") as handle:
                raw = handle.read(16385)
            if not 0 < len(raw) <= 16384:
                raise ValueError("invalid camera profile size")
            object.__setattr__(self, "profile_digest", hashlib.sha256(raw).hexdigest())

    def check(self, metadata: Record) -> None:
        self.sources.check(metadata)
        profile = metadata.get("profile")
        digest = hashlib.sha256(profile.encode()).hexdigest() if profile is not None else None
        if digest != self.profile_digest:
            raise ValueError("wrong camera profile")
        if metadata.get("placement") != self.placement:
            raise ValueError("wrong camera placement")
        if metadata.get("position") != self.position or metadata.get("collectionID") != (
            str(self.collection).upper() if self.collection else None
        ):
            raise ValueError("wrong camera position or collection")

    def task(self) -> list[str]:
        if not self.scenario:
            return ["--targets", str(self.count)]
        return scenario_options(self.scenario, "--scenario")

    def options(self) -> list[str]:
        values = []
        if self.corners:
            values.extend(["--screen-corners-mm", ",".join(map(str, self.corners))])
        if self.placement is not None:
            fields = (self.placement[k] for k in ("source", *_PLACEMENT_AXES))
            values.extend(["--camera-placement", ",".join(map(str, fields))])
        if self.profile and self.profile_digest:
            values.extend(
                [
                    "--camera-profile",
                    str(local(self.profile)),
                    "--camera-profile-sha256",
                    self.profile_digest,
                ]
            )
        for name, value in (
            ("--camera-position", self.position),
            ("--collection-id", self.collection),
            ("--zoom-setting", self.zoom),
            ("--lighting", self.lighting),
            ("--distance-mm", self.distance),
        ):
            if value is not None:
                values.extend([name, str(value)])
        return values + self.sources.flags()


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


def capture(folder: Path, camera: str, mode: str, plan: Plan, day: date) -> None:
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
        "--capture-day",
        day.isoformat(),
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


def day_assignments(base: Path) -> Iterator[tuple[date, str, str]]:
    """Read split reservations without opening streams outside the selected collection."""
    root = base.parent if base.name == "gaze" and base.parent.name == "data" else base
    previous: dict[date, str] = {}
    for directory, folders, files in root.walk(on_error=_unreadable):
        if "catalog.json" not in files and "catalog.json" not in folders:
            continue
        relative = str((directory / "catalog.json").relative_to(root))
        try:
            path = child(root, relative)
            if not path.is_file():
                raise ValueError("expected a catalog file")
            rows = document(path)
            if not isinstance(rows, list):
                raise ValueError("expected an array")
            assignments = [(date.fromisoformat(e["day"]), e["split"]) for e in rows]
            if any(
                assigned.isoformat() != row["day"] or label not in CATALOG_SPLITS
                for (assigned, label), row in zip(assignments, rows, strict=True)
            ):
                raise ValueError("invalid day or split")
        except (KeyError, TypeError, ValueError, OSError) as error:
            raise ValueError(f"Cannot check {relative}: {error}") from error
        for assigned, label in assignments:
            if previous.setdefault(assigned, label) != label:
                raise ValueError(f"Conflicting split assignment for {assigned} in {relative}.")
            yield assigned, label, relative


def check_day(base: Path, day: date, split: str) -> None:
    for assigned, label, relative in day_assignments(base):
        if assigned == day and label != split:
            raise ValueError(f"{day} already belongs to {label} in {relative}.")


def _unreadable(error: OSError) -> None:
    raise error


def check_deadline(seconds: int, now: datetime) -> None:
    # Compare local dates after elapsed time, including daylight saving transitions.
    if datetime.fromtimestamp(now.timestamp() + seconds).date() != now.date():
        raise ValueError("finish before local midnight or select a shorter recording")


def recording_data(volume: Path | None) -> Path:
    if volume is None:
        return child(ROOT, "data")
    if not volume.is_absolute() or volume.resolve(strict=True) != volume:
        raise ValueError("select the absolute mount path of a local SD card without links")
    # Use the same volume, cloud and checkout checks as the recording wizard.
    host = APP / "Contents/MacOS/Eyelevel"
    result = subprocess.run(
        [str(host), "--prepare-recording-volume", str(volume)],
        capture_output=True,
        text=True,
        timeout=30,
    )
    if result.returncode:
        raise ValueError(result.stdout.strip() or "cannot prepare the recording volume")
    data = child(volume, "Eyelevel/data")
    if json.loads(result.stdout) != str(data) or not data.is_dir():
        raise ValueError("the recording folder is not on the selected card")
    return local(data)


def record(
    split: str, camera: str | None, mode: str, plan: Plan, *, volume: Path | None = None
) -> Path:
    data = recording_data(volume)
    data.mkdir(mode=0o700, exist_ok=True)
    base = child(local(data), "gaze")
    preflight(base.parent, mode, plan.seconds, plan.sources)
    check_deadline(plan.seconds, datetime.now())
    base.mkdir(mode=0o700, exist_ok=True)
    day = date.today()
    check_day(base, day, split)
    if camera is None:
        camera = choose_camera(base)
    if day != date.today():
        raise ValueError("day changed during camera selection")
    check_deadline(plan.seconds, datetime.now())
    folder = child(base, f"{day}-{split}-{uuid4().hex[:8]}")
    folder.mkdir(mode=0o700)
    guide = (
        "Follow the instructions on screen."
        if plan.scenario
        else "Look at the arrow for half a second, then press the matching arrow key."
    )
    print(f"Recording in {folder}. {guide}", flush=True)
    capture(folder, camera, mode, plan, day)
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
    if datetime.fromisoformat(metadata["started"]).date() != day:
        raise ValueError("recorded start date differs from the selected day")
    key = hashlib.sha256(camera.encode()).hexdigest()
    if metadata["mode"]["cameraKey"] != key or metadata["plannedTargets"] != plan.count:
        raise ValueError("wrong camera or target plan")
    plan.check(metadata)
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
        _publish_catalog(catalog, json.dumps([entry]).encode())
    finally:
        os.close(descriptor)
    return catalog


def _publish_catalog(catalog: Path, contents: bytes) -> None:
    with tempfile.NamedTemporaryFile(dir=catalog.parent) as output:
        output.write(contents)
        output.flush()
        os.fsync(output.fileno())
        try:
            os.link(output.name, catalog)
            return
        except OSError as error:
            if error.errno not in (errno.ENOTSUP, errno.EOPNOTSUPP):
                raise
    # exFAT cannot link the flushed file. Never replace another catalog.
    descriptor = os.open(catalog, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        with os.fdopen(descriptor, "wb") as dest:
            dest.write(contents)
            dest.flush()
            os.fsync(dest.fileno())
    except OSError:
        catalog.unlink(missing_ok=True)
        raise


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
