"""Build a one-camera request from explicit settings and local operator observations."""

import argparse
from datetime import date, datetime
from pathlib import Path
from uuid import UUID, uuid4

from . import scenarios
from .files import Record
from .gaze_capture import (
    APP,
    Plan,
    Sources,
    camera_placement,
    check_day,
    check_deadline,
    preflight,
)
from .scenario import SPLITS

HOST = APP / "Contents/MacOS/Eyelevel"
NOTES = ("glasses", "clothing", "background", "light_sources", "posture", "notes")
DEFAULT = {
    "name": "pilot",
    "split": "train",
    "seconds": 90,
    "seed": 1,
    "rounds": 1,
    "camera": "built-in",
    "format": "1280x720",
}


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    result.add_argument(
        "--volume", type=Path, help="Mounted SD card, for example /Volumes/SanDisk512"
    )
    commands = result.add_subparsers(dest="command", required=True)
    for name in ("status", "history", "cameras"):
        commands.add_parser(name)
    for name in ("start", "pause", "stop", "remove", "report"):
        cmd = commands.add_parser(name, allow_abbrev=False)
        cmd.add_argument("id")
        if name == "start":
            for flag in ("record-screen", "system-audio", "microphone"):
                cmd.add_argument("--" + flag, action="store_true")
    resume = commands.add_parser("resume")
    resume.add_argument("id")
    resume.add_argument("--seconds", type=int)
    prepare = commands.add_parser("prepare", allow_abbrev=False, argument_default=argparse.SUPPRESS)
    prepare.add_argument("--reuse", help="Copy conditions from a queued or recorded ID")
    prepare.add_argument("--name", choices=SPLITS)
    prepare.add_argument("--screen-corners-mm", nargs=9, type=float)
    prepare.add_argument("--distance-mm", type=float)
    for field in ("seconds", "rounds", "seed"):
        prepare.add_argument("--" + field, type=int)
    for field in (
        "camera",
        "format",
        "camera_position",
        "camera_placement",
        "lighting",
        "split",
        "camera_profile",
        "zoom_setting",
        "repeat_steps",
        *NOTES,
    ):
        prepare.add_argument("--" + field.replace("_", "-"))
    return result


def settings(base: Record, changes: Record) -> Record:
    values = {**DEFAULT, **base}
    if any(
        values.get(k) != changes.get(k, values.get(k)) for k in ("camera", "format", "zoom_setting")
    ):
        for key in ("camera_profile", "zoom_setting", "camera_position"):
            values.pop(key, None)
    if any(
        base.get(k) != changes.get(k, base.get(k))
        for k in ("camera_position", "camera_placement", "camera", "format", "zoom_setting")
    ):
        for key in ("camera_placement", "screen_corners_mm", "distance_mm"):
            values.pop(key, None)
    values.pop("repeat_steps", None)
    for key, value in changes.items():
        if value == "" and key not in DEFAULT:
            values.pop(key, None)
        else:
            values[key] = value
    validate_values(values)
    return values


def validate_values(values: Record) -> None:
    if not values["camera"].strip() or values["camera"].startswith("-"):
        raise ValueError("select a physical camera")
    for key, value in values.items():
        if isinstance(value, str) and (
            not value.strip()
            or "\0" in value
            or len(value.encode()) > 2048
            or (key not in NOTES and value.startswith("--"))
        ):
            raise ValueError(f"invalid {key}")


def capture_plan(values: Record, sources: Sources) -> Plan:
    validate_values(values)
    options = argparse.Namespace(
        command="plan",
        host=HOST,
        name=values["name"],
        split=values["split"],
        rounds=values["rounds"],
        seed=values["seed"],
        repeat_steps=values.get("repeat_steps"),
    )
    scenario = scenarios.run(options)
    placement = values.get("camera_placement")
    profile = values.get("camera_profile")
    return scenarios.recording_plan(
        argparse.Namespace(
            seconds=values["seconds"],
            camera_profile=Path(profile) if profile else None,
            camera_placement=camera_placement(placement) if placement else None,
            collection_id=UUID(values["collection"]),
            record_screen=sources.screen,
            system_audio=sources.system_audio,
            microphone=sources.microphone,
            **{
                key: values.get(key)
                for key in (
                    "camera_position",
                    "lighting",
                    "distance_mm",
                    "zoom_setting",
                    "screen_corners_mm",
                )
            },
        ),
        scenario,
    )


def inspect_plan(data: Path, values: Record, sources: Sources) -> tuple[Plan, Record]:
    plan = capture_plan(values, sources)
    required = preflight(data, values["format"], plan.seconds, sources)
    check_deadline(plan.seconds, datetime.now())
    check_day(data, date.today(), values["split"])
    return plan, {
        "steps": plan.count,
        "required_bytes": required,
        "profile_digest": plan.profile_digest,
    }


def prepare(data: Path, values: Record) -> Record:
    values.setdefault("collection", str(uuid4()))
    _, info = inspect_plan(data, values, Sources())
    return {"id": uuid4().hex, "settings": values, **info}


def continuation(item: Record, result: Record, seconds: int | None) -> Record:
    if not result.get("missing") or result["recommendation"] == "check_capture_and_repeat":
        raise ValueError("no verified steps to resume")
    values = item["settings"].copy()
    values["repeat_steps"] = ",".join(map(str, result["missing"]))
    values["seconds"] = (
        seconds if seconds is not None else result.get("remainingSeconds", values["seconds"])
    )
    return values
