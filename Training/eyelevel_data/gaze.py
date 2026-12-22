"""Record and evaluate personal fixed-head gaze on a local display."""

import argparse
import json
import subprocess
from collections.abc import Iterable, Iterator
from dataclasses import replace
from datetime import date
from pathlib import Path

from .core import Dataset, Frame, Source
from .files import Record
from .fixation_review import review
from .fixations import fixations, partition
from .gaze_capture import HOST, Plan, check_pair, check_session, record
from .gaze_metrics import Geometry, Sample, Screen, calibrate, evaluate
from .irises import with_irises


def player(source: Source, host: Path) -> Iterator[Frame]:
    yield from with_irises(source.read(), detector_rows(source, host, "--check-irises"))


def detector_rows(source: Source, host: Path, mode: str) -> Iterator[str]:
    if not source.directory:
        raise ValueError("expected a recorder stream")
    command = [str(host.resolve(strict=True)), mode, "--frames", str(source.directory)]
    with subprocess.Popen(command, stdout=subprocess.PIPE, text=True) as proc:
        if proc.stdout is None:
            raise RuntimeError("cannot start the detector")
        try:
            yield from proc.stdout
        except BaseException:
            proc.kill()
            raise
        if proc.wait() != 0:
            raise RuntimeError("detector export failed")


def checked(frames: Iterable[Frame], layout: list[tuple]) -> Iterator[Frame]:
    for frame in frames:
        current = (frame.planes[0].shape, frame.labels["pixelFormat"], frame.labels["effects"])
        if not layout:
            layout.append(current)
        if layout[0] != current:
            raise ValueError("camera image format or effects changed")
        if frame.index and frame.reset:
            raise ValueError("capture time gap, repeat this session")
        yield frame


def collect(source: Source, settle: float, margin: float = 0) -> tuple[list[Sample], Record]:
    log = source.targets
    if log is None:
        raise ValueError("missing target log")
    inset = log.display["topInsetPoints"] / log.display["heightPoints"]
    samples = []
    for item in fixations(source, settle, margin):
        right, left = item.frame.labels["iris_detection"]
        target = (item.x, inset + (1 - inset) * item.y)
        step = item.frame.labels.get("scenario_step")
        samples.append(
            Sample(
                (source.stream.session, item.target_index),
                target,
                (right.uv, left.uv),
                step["pose"] if step else "unknown",
                item.frame.labels.get("head_geometry"),
                item.frame.labels.get("stabilized"),
            )
        )
    ends = log.events[1::2]
    result = {
        "planned": (source.metadata or {}).get("plannedTargets"),
        "shown": len(ends),
        "wrong": sum(
            e["kind"] == "answered" and e["answer"] != e["target"]["orientation"] for e in ends
        ),
        "timeout": sum(e["kind"] == "timeout" for e in ends),
        "interrupted": sum(e["kind"] == "interrupted" for e in ends),
        "ended": sum(e["kind"] == "ended" for e in ends),
        "timing": {**log.timing_report(), "margin_ms": margin * 1000, "settle_seconds": settle},
        "correct": sum(
            e.get("answer") == e["target"]["orientation"] and e["kind"] == "answered" for e in ends
        ),
        "eligible": len({s.key for s in samples}),
        "positions": len({s.target for s in samples}),
        "frames": len(samples),
        "both_visible": sum(None not in s.eyes for s in samples),
    }
    return samples, result


def analyze(source: Source, args: argparse.Namespace, layout: list[tuple]):
    enriched = replace(source, read=lambda: checked(player(source, args.host), layout))
    samples, report = collect(enriched, args.settle, args.timing_margin_ms / 1000)
    limit = getattr(args, "max_iris_deviation", None)
    if limit is not None and source.stream.split == "train":
        samples, report["iris_review"] = review(samples, limit)
    return samples, report


def measurement_metadata(source: Source) -> Record:
    if source.stream.split not in ("train", "evaluator"):
        raise ValueError("gaze measurement requires a train or evaluator session")
    if not source.metadata or source.metadata.get("synthetic") is not False:
        raise ValueError("expected independent physical recording metadata")
    return source.metadata


def score(train: Path, evaluation: Path, args: argparse.Namespace) -> Record:
    check_pair(train, evaluation)
    first, second = check_session(train), check_session(evaluation)
    measurement_metadata(first)
    measurement_metadata(second)
    partition(Dataset([first, second]))
    assert second.targets
    display = second.targets.display
    geometry = Geometry(*args.geometry_mm) if args.geometry_mm else None
    if geometry:
        for recorded in (first, second):
            geometry.check_distance(recorded.metadata)
    screen = Screen((display["widthPixels"], display["heightPixels"]), geometry)
    layout = []
    calibration, a = analyze(first, args, layout)
    observations, b = analyze(second, args, layout)
    return {
        "method": "fixed_head_affine_iris_uv",
        "camera_calibration": "checkerboard"
        if (second.metadata or {}).get("profile")
        else "unmeasured",
        "unit": "pixels and estimated degrees" if geometry else "pixels only",
        "display_pixels": screen.pixels,
        "settle_seconds": args.settle,
        "geometry_mm": args.geometry_mm,
        "calibration": a,
        "evaluation": b,
        "errors": evaluate(calibration, observations, screen),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True, dest="command")
    capture = commands.add_parser("record", help="Start one recording with fixation targets")
    capture.add_argument("split", choices=["train", "evaluator"])
    capture.add_argument(
        "--volume", type=Path, help="Mounted SD card, for example /Volumes/SanDisk512"
    )
    capture.add_argument("--camera", help="Exact ID from --list-cameras, or choose interactively")
    capture.add_argument("--format", default="1280x720")
    capture.add_argument("--seconds", type=int, default=180)
    capture.add_argument("--targets", type=int, default=50)
    capture.add_argument("--camera-profile", type=Path)
    capture.add_argument("--zoom-setting")
    capture.add_argument("--lighting")
    capture.add_argument("--screen-corners-mm", type=float, nargs=9)
    capture.add_argument("--distance-mm", type=float)
    check = commands.add_parser("check", help="Check one capture without recording again")
    check.add_argument("catalog", type=Path)
    run = commands.add_parser("score", help="Fit on train and measure on a separate day")
    run.add_argument("train", type=Path)
    run.add_argument("evaluation", type=Path)
    capture.add_argument("--train", type=Path, help="Score evaluator against this catalog")
    for command in (capture, run):
        command.add_argument(
            "--geometry-mm",
            nargs=6,
            type=float,
            metavar=("WIDTH", "HEIGHT", "DISTANCE", "X", "Y", "IPD"),
        )
    for command in (capture, check, run):
        command.add_argument("--host", type=Path, default=HOST)
        command.add_argument("--timing-margin-ms", type=float, default=0)
        command.add_argument("--settle", type=float, default=0.3)
    for command in (check, run):
        command.add_argument(
            "--max-iris-deviation",
            type=float,
            help="Training visit limit in normalized iris coordinates",
        )
    args = parser.parse_args()
    try:
        result = dispatch(args)
        print(json.dumps(result, indent=2, allow_nan=False))
    except (
        ValueError,
        RuntimeError,
        KeyError,
        OSError,
        EOFError,
        subprocess.SubprocessError,
    ) as exc:
        parser.exit(1, f"Cannot complete gaze measurement: {exc}\n")


def validate_capture(args: argparse.Namespace) -> None:
    geometry = Geometry(*args.geometry_mm) if args.geometry_mm else None
    if geometry and not args.train:
        raise ValueError("use --geometry-mm with --train or score")
    if args.train:
        source = check_session(args.train)
        metadata = measurement_metadata(source)
        if metadata.get("distanceMM") != args.distance_mm:
            raise ValueError("requested distance differs from recorded distance")
        if geometry:
            geometry.check_distance(metadata)
        if (
            args.split != "evaluator"
            or source.stream.split != "train"
            or source.stream.day >= date.today()
        ):
            raise ValueError("select a training catalog from an earlier day for evaluator")


def dispatch(args: argparse.Namespace) -> Record:
    if not args.host.is_file():
        raise ValueError(f"build the analysis host first: {args.host}")
    if not 0 <= args.settle < 5:
        raise ValueError("settling time must be in [0, 5) seconds")
    if not 0 <= args.timing_margin_ms < (5 - args.settle) * 500:
        raise ValueError("timing margin must leave a nonempty answer window")
    if args.command == "score":
        return score(args.train, args.evaluation, args)
    if args.command == "record":
        validate_capture(args)
        plan = Plan(
            args.seconds,
            args.targets,
            args.camera_profile,
            args.zoom_setting,
            args.lighting,
            args.distance_mm,
            args.screen_corners_mm,
        )
        path = record(args.split, args.camera, args.format, plan, volume=args.volume)
        print(f"Catalog: {path}", flush=True)
        if args.train:
            return score(args.train, path, args)
    else:
        path = args.catalog
    return check_catalog(check_session(path), args)


def check_catalog(source: Source, args: argparse.Namespace) -> Record:
    measurement_metadata(source)
    if source.stream.split != "train" and getattr(args, "max_iris_deviation", None) is not None:
        raise ValueError("iris review requires a training catalog")
    samples, report = analyze(source, args, [])
    if "iris_review" in report:
        return report
    if source.stream.split == "train":
        for side in range(2):
            calibrate(samples, side)
    if not samples or not any(any(s.eyes) for s in samples):
        raise ValueError("no eligible visible fixations")
    return report


if __name__ == "__main__":
    main()
