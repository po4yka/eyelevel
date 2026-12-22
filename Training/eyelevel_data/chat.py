"""Control one local guided recording at a time. Only start can open media sources."""

import argparse
import fcntl
import json
import os
import re
import subprocess
import tempfile
from datetime import date, datetime
from pathlib import Path

from .chat_plan import HOST, continuation, inspect_plan, parser, prepare, settings
from .files import Record, child, document, local
from .gaze_capture import Sources, recording_data


def save(path: Path, value: Record) -> None:
    raw = json.dumps(value, allow_nan=False, ensure_ascii=False).encode()
    if len(raw) > 1 << 20:
        raise ValueError("queue is full")
    with tempfile.NamedTemporaryFile(dir=path.parent, delete_on_close=False) as out:
        out.write(raw)
        out.flush()
        os.fsync(out.fileno())
        Path(out.name).replace(path)


def folder(data: Path, token: str) -> Path:
    if not re.fullmatch("[0-9a-f]{32}", token):
        raise ValueError("invalid recording ID")
    return child(data, "gaze/chat-" + token)


def running(path: Path) -> bool:
    log = child(path, "capture.log")
    if not log.exists():
        return False
    with log.open("rb") as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return True
    return False


def phase(path: Path) -> str:
    if (path / "verifying").exists():
        return "verifying"
    for action in ("stop", "pause"):
        if (path / action).exists():
            return action + "_requested"
    return "recording" if (path / "recording").exists() else "starting"


def report(path: Path) -> Record:
    item = document(child(path, "environment.json"))
    if path.name != "chat-" + item["id"]:
        raise ValueError("wrong attempt ID")
    if running(path):
        return {**item, "status": phase(path)}
    result = child(path, "chat-result.json")
    catalog = child(path, "catalog.json")
    if not result.is_file() or not catalog.is_file():
        return {
            **item,
            "status": "failed",
            "recommendation": "check_capture_and_repeat",
            "log": str(path / "capture.log"),
        }
    summary = document(result)
    snapshot = document(child(path, "recording-report.json"))
    validate_report(summary, snapshot, document(catalog))
    state = "paused" if summary["recommendation"] == "resume" else "finished"
    return {**item, "status": state, "result": summary, "catalog": str(catalog)}


def validate_report(summary: Record, snapshot: Record, entries: list[Record]) -> None:
    if (
        len(entries) != 1
        or summary["sessionID"] != snapshot["sessionID"]
        or entries[0]["path"] != snapshot["stream"]
    ):
        raise ValueError("session identity mismatch")
    missing = [
        visit["sourceIndex"]
        for visit in snapshot["visits"]
        if visit["outcome"] not in ("correct", "completed")
    ]
    if (
        summary["missing"] != missing
        or summary.get("remainingSeconds") != snapshot.get("remainingSeconds")
        or summary["frames"] != snapshot["frames"]
        or snapshot["frames"] < 2
        or any(snapshot[key] for key in ("failed", "dropped", "changes", "gaps"))
    ):
        raise ValueError("unusable or inconsistent recording report")


def lookup(data: Path, state: Record, token: str) -> Record:
    for item in state["queue"]:
        if item["id"] == token:
            return item
    return report(folder(data, token))


def enqueue(data: Path, state: Record, args: argparse.Namespace) -> Record:
    if args.command == "resume":
        previous = report(folder(data, args.id))
        if previous["status"] not in ("finished", "paused"):
            raise ValueError("wait for a verified report")
        values = continuation(previous, previous["result"], args.seconds)
        item = prepare(data, values)
        if item["profile_digest"] != previous["profile_digest"]:
            raise ValueError("lens profile changed")
        item["continued_from"] = args.id
    else:
        changes = vars(args).copy()
        changes.pop("command")
        changes.pop("volume", None)
        source = changes.pop("reuse", None)
        base = lookup(data, state, source)["settings"] if source else {}
        values = settings(base, changes)
        if values != base:
            values.pop("collection", None)
        item = prepare(data, values)
    if args.command == "resume":
        state["queue"].insert(0, item)
    else:
        state["queue"].append(item)
    return item


def launch(path: Path, state: Record, sources: Sources) -> None:
    item = state["queue"][0]
    values = item["settings"]
    plan, info = inspect_plan(path.parent.parent, values, sources)
    if info["profile_digest"] != item["profile_digest"]:
        raise ValueError("lens profile changed since preparation")
    cmd = [
        str(HOST),
        "--record",
        str(path),
        str(plan.seconds),
        "--session-day",
        date.today().isoformat(),
        "--chat-control",
        *plan.task(),
        "--camera",
        values["camera"],
        "--format",
        values["format"],
        *plan.options(),
    ]
    path.mkdir(mode=0o700)
    save(
        child(path, "environment.json"),
        {
            **item,
            **info,
            "sources": sources.flags(),
            "requested": datetime.now().astimezone().isoformat(),
        },
    )
    log = child(path, "capture.log")
    log.touch(mode=0o600, exist_ok=False)
    state["last"] = state["queue"].pop(0)["id"]
    save(child(path.parent.parent, "chat/queue.json"), state)
    with log.open("wb") as output:
        # The host inherits the lock on stdout until exit, even if the chat client exits.
        fcntl.flock(output, fcntl.LOCK_EX)
        subprocess.Popen(
            cmd,
            stdin=subprocess.DEVNULL,
            stdout=output,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )


def control(path: Path, action: str) -> Record:
    if not running(path) or phase(path) not in ("starting", "recording"):
        raise ValueError("no controllable recording for this ID")
    child(path, action).touch(mode=0o600, exist_ok=False)
    return report(path)


def change(data: Path, state: Record, args: argparse.Namespace) -> Record:
    if args.command in ("prepare", "resume"):
        return enqueue(data, state, args)
    if args.command == "remove":
        item = next((x for x in state["queue"] if x["id"] == args.id), None)
        if not item:
            raise ValueError("unknown queue entry")
        state["queue"].remove(item)
        return {"removed": args.id}
    path = folder(data, args.id)
    if args.command in ("pause", "stop"):
        return control(path, args.command)
    if args.command != "start":
        raise ValueError("unknown action")
    if state["last"] and running(folder(data, state["last"])):
        raise ValueError("recording already active")
    if not state["queue"] or state["queue"][0]["id"] != args.id:
        raise ValueError("start requires the first queued ID")
    sources = Sources(args.record_screen, args.system_audio, args.microphone)
    launch(path, state, sources)
    return report(path)


def execute(data: Path, args: argparse.Namespace) -> Record:
    if args.command == "cameras":
        return {
            "devices": subprocess.check_output([str(HOST), "--list-cameras"], text=True, timeout=15)
        }
    data.mkdir(mode=0o700, exist_ok=True)
    data = local(data)
    private = child(data, "chat")
    private.mkdir(mode=0o700, exist_ok=True)
    child(data, "gaze").mkdir(mode=0o700, exist_ok=True)
    file = child(private, "queue.json")
    with child(private, "lock").open("ab") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        state = document(file) if file.exists() else {"last": None, "queue": []}
        if args.command == "status":
            latest = report(folder(data, state["last"])) if state["last"] else None
            return {"queue": state["queue"], "latest": latest}
        if args.command == "report":
            return report(folder(data, args.id))
        if args.command == "history":
            return history(data)
        result = change(data, state, args)
        if args.command in ("prepare", "remove", "resume"):
            save(file, state)
        return result


def history(data: Path) -> Record:
    items = []
    for path in child(data, "gaze").glob("chat-*"):
        if re.fullmatch("chat-[0-9a-f]{32}", path.name):
            item = report(child(data, "gaze/" + path.name))
            items.append({k: item[k] for k in ("id", "requested", "status")})
    return {"attempts": sorted(items, key=lambda x: x["requested"], reverse=True)}


def main() -> None:
    cli = parser()
    try:
        args = cli.parse_args()
        result = execute(recording_data(args.volume), args)
        print(json.dumps(result, ensure_ascii=False, allow_nan=False, indent=2))
    except (
        OSError,
        ValueError,
        KeyError,
        IndexError,
        TypeError,
        subprocess.SubprocessError,
    ) as exc:
        cli.exit(1, f"Recording control failed: {exc}\n")


if __name__ == "__main__":
    main()
