"""Plan, rehearse, record or verify one guided session."""

import argparse
import json
import subprocess
from collections import Counter
from pathlib import Path
from uuid import UUID

from .coverage import collection
from .coverage_plan import Goal, matrix
from .coverage_scan import Policy, scan
from .files import Record
from .gaze_capture import (
    APP,
    HOST,
    Plan,
    Sources,
    camera_placement,
    check_session,
    record,
    scenario_options,
)
from .scenario import SPLITS, selected_steps, validate
from .targets import Targets


def report(log: Targets, frames: Counter[int]) -> Record:
    plan = log.display["scenario"]
    blocks: dict[int, Record] = {}
    for step in plan["steps"]:
        block = blocks.setdefault(
            step["block"],
            {
                "block": step["block"],
                "task": step["task"],
                "pose": step["pose"],
                "planned": 0,
                "correct": 0,
                "wrong": 0,
                "timeout": 0,
                "interrupted": 0,
                "ended": 0,
                "completed": 0,
                "missing": 0,
                "no_frames": 0,
                "frames": 0,
            },
        )
        index = step["target"]["index"]
        block["planned"] += 1
        if 2 * index >= len(log.events):
            block["missing"] += 1
            continue
        end = log.events[2 * index + 1]
        outcome = end["kind"]
        if outcome == "answered":
            outcome = "correct" if end["answer"] == end["target"]["orientation"] else "wrong"
        block[outcome] += 1
        block["frames"] += frames[index]
        block["no_frames"] += int(not frames[index])
    return {
        "scenario": plan["name"],
        "seed": plan["seed"],
        "rounds": plan["rounds"],
        "split": plan["split"],
        "timing": log.timing_report(),
        "complete": all(
            b["correct"] + b["completed"] == b["planned"] and not b["no_frames"]
            for b in blocks.values()
        ),
        "blocks": list(blocks.values()),
    }


def check(path: Path, *, dataset_coverage: bool = False) -> Record:
    source = check_session(path)
    log = source.targets
    if not log or "scenario" not in log.display:
        raise ValueError("expected a guided recording")
    observed = scan(source, Policy())
    if observed.exclusions:
        raise ValueError(f"unusable recording: {observed.exclusions}")
    frames = Counter({i: v.frames for i, v in enumerate(observed.visits)})
    result = report(log, frames)
    goal = Goal(source.stream.split, observed.name, log.display["scenario"]["rounds"])
    scenario = log.display["scenario"]
    selection = scenario["steps"] if scenario["version"] == 2 else None
    result["coverage"] = matrix([observed], goal, None, selection=selection)
    if selection:
        result["source_steps"] = scenario["sourceSteps"]
    result["outcomes"] = observed.summary()["outcomes"]
    result["complete"] = result["complete"] and not result["coverage"]["missing_cells"]
    if dataset_coverage:
        result["dataset_coverage"] = collection(path, observed)
    return result


def run(args: argparse.Namespace) -> Record:
    if args.command == "check":
        return check(args.catalog, dataset_coverage=args.dataset_coverage)
    spec = vars(args).copy()
    if (
        args.split not in SPLITS[args.name]
        or not 1 <= args.rounds <= 10
        or not 0 <= args.seed < 2**32
    ):
        raise ValueError("invalid scenario split, rounds or seed")
    if args.repeat_steps is not None:
        indices = [int(i) for i in args.repeat_steps.split(",")]
        if ",".join(map(str, indices)) != args.repeat_steps:
            raise ValueError("invalid repeat indices")
        spec.update(version=2, sourceSteps=indices)
        list(selected_steps(spec))
    host = APP / "Contents/MacOS/Eyelevel" if args.command == "record" else args.host
    cmd = [str(host.resolve(strict=True)), *scenario_options(spec, "--plan-scenario")]
    plan = json.loads(subprocess.check_output(cmd, timeout=10))
    validate(plan)
    if any(plan.get(k) != spec.get(k) for k in ("name", "split", "seed", "rounds", "sourceSteps")):
        raise ValueError("host returned a different plan")
    if args.command == "plan":
        return plan
    if args.command == "rehearse":
        subprocess.run([cmd[0], *scenario_options(spec, "--rehearse-scenario")], check=True)
        return {}
    capture = recording_plan(args, plan)
    path = record(args.split, args.camera, args.format, capture, volume=args.volume)
    print(f"Catalog: {path}", flush=True)
    return check(path, dataset_coverage=args.dataset_coverage)


def recording_plan(args: argparse.Namespace, plan: Record) -> Plan:
    minimum = sum(step["seconds"] + 0.7 for step in plan["steps"])
    if args.seconds <= minimum:
        raise ValueError(f"allow more than {minimum:.1f} seconds for steps, answers and breaks")
    return Plan(
        args.seconds,
        len(plan["steps"]),
        args.camera_profile,
        args.zoom_setting,
        args.lighting,
        args.distance_mm,
        args.screen_corners_mm,
        plan,
        position=args.camera_position,
        placement=args.camera_placement,
        collection=args.collection_id,
        sources=Sources(args.record_screen, args.system_audio, args.microphone),
    )


def command_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest="command", required=True)
    verify = modes.add_parser("check")
    verify.add_argument("catalog", type=Path)
    verify.add_argument("--dataset-coverage", action="store_true")
    for action in ("plan", "rehearse", "record"):
        sub = modes.add_parser(action)
        sub.add_argument("name", choices=SPLITS)
        sub.add_argument("--split", required=True)
        sub.add_argument("--seed", type=int, default=1)
        sub.add_argument("--rounds", type=int, default=1)
        sub.add_argument("--repeat-steps")
        if action != "record":
            sub.add_argument("--host", type=Path, default=HOST)
            continue
        sub.add_argument("--dataset-coverage", action="store_true")
        sub.add_argument(
            "--volume", type=Path, help="Mounted SD card, for example /Volumes/SanDisk512"
        )
        sub.add_argument("--seconds", type=int, required=True)
        sub.add_argument("--camera")
        sub.add_argument("--format", default="1280x720")
        sub.add_argument("--camera-profile", type=Path)
        sub.add_argument("--camera-position")
        sub.add_argument("--camera-placement", type=camera_placement)
        sub.add_argument("--collection-id", type=UUID)
        sub.add_argument("--record-screen", action="store_true")
        sub.add_argument("--system-audio", action="store_true")
        sub.add_argument("--microphone", action="store_true")
        sub.add_argument("--zoom-setting")
        sub.add_argument("--lighting")
        sub.add_argument("--distance-mm", type=float)
        sub.add_argument("--screen-corners-mm", type=float, nargs=9)
    return parser


def main() -> None:
    parser = command_parser()
    try:
        result = run(parser.parse_args())
        if result:
            print(json.dumps(result, indent=2, allow_nan=False))
        if result.get("complete") is False:
            parser.exit(
                1, "Incomplete scenario. Inspect the blocks before you repeat the session.\n"
            )
    except (OSError, KeyError, TypeError, ValueError, EOFError, subprocess.SubprocessError) as exc:
        parser.exit(1, f"Scenario failed: {exc}\n")


if __name__ == "__main__":
    main()
