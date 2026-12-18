"""Run an independent local evaluation without access to a camera."""

import argparse
import json
import subprocess
from pathlib import Path

from . import direction_eval, gaze, gaze_profile
from .anchor_metrics import compare
from .anchor_review import label, reviewed
from .files import Record, save
from .gaze_capture import HOST, check_session
from .recorder import recordings
from .tracking import with_tracking


def dispatch(args: argparse.Namespace) -> Record:
    if args.command == "verify-map":
        source = check_session(args.fit)
        gaze_profile.validate_fit(source, False)
        gaze_profile.timing(args)
        gaze_profile.load(args.profile, source, args, [])
        return {"verified": True}
    if args.command == "calibrate":
        return gaze_profile.create(check_session(args.fit), args)
    if args.command == "gaze":
        return direction_eval.run(args)
    data = recordings(args.catalog)
    if len(data.sources) != 1:
        raise ValueError("select a single recording")
    source = data.sources[0]
    if (
        source.stream.split not in ("validation", "evaluator")
        or not source.metadata
        or source.metadata["synthetic"]
    ):
        raise ValueError("select a physical validation or evaluator session")
    if args.command == "label":
        return {"references": str(label(args.catalog, source.read(), args.stride))}
    frames = with_tracking(
        gaze.player(source, args.host), gaze.detector_rows(source, args.host, "--check-tracking")
    )
    return {
        **direction_eval.describe(source),
        "camera": source.stream.camera,
        "dropped": source.dropped,
        **compare(reviewed(args.catalog, frames)),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    review = commands.add_parser("label", help="Mark source frames before detector export")
    review.add_argument("catalog", type=Path)
    review.add_argument("--stride", type=int, default=30)
    anchors = commands.add_parser("anchors", help="Compare with manual references")
    anchors.add_argument("catalog", type=Path)
    direction = commands.add_parser("gaze", help="Fit once and score independent days")
    fit = commands.add_parser("calibrate", help="Save fixed gaze maps for both eyes")
    verify = commands.add_parser("verify-map", help="Verify a personal map before live use")
    verify.add_argument("--profile", required=True, type=Path)
    verify.add_argument("--expected-hash", required=True)
    verify.set_defaults(instrument=False)
    for command in (direction, fit):
        command.add_argument("--instrument", action="store_true", help="Fit on fine evaluator data")
    for command in (direction, fit, verify):
        command.add_argument("fit", type=Path)
        command.add_argument("--settle", type=float, default=0.3)
        command.add_argument("--timing-margin-ms", type=float, default=0)
    direction.add_argument("--events", action="store_true", help="Detect fixations and saccades")
    direction.add_argument("--stabilize", choices=["balanced", "steady"])
    direction.add_argument("held", type=Path, nargs="+")
    direction.add_argument("--geometry-mm", type=float, nargs=6)
    direction.add_argument("--expected-hash", help="SHA-256 of the selected profile file")
    direction.add_argument("--profile", type=Path, help="Use frozen maps without refitting")
    fit.add_argument("--output", required=True, type=Path, help="New profile under local data/")
    fit.add_argument("--host", type=Path, default=HOST)
    for command in (direction, anchors):
        command.add_argument("--host", type=Path, default=HOST)
        command.add_argument("--output", type=Path, help="New JSON file under local data/")
    try:
        args = parser.parse_args()
        compact = args.command == "gaze" and (args.events or args.stabilize)
        result = json.dumps(dispatch(args), indent=None if compact else 2, allow_nan=False)
        if compact and len(result) + 1 > 32 * 1024 * 1024:
            raise ValueError("report exceeds 32 MiB, select fewer evaluation sessions")
        if output := getattr(args, "output", None):
            save(output, result)
        else:
            print(result)
    except (
        OSError,
        KeyError,
        TypeError,
        ValueError,
        RuntimeError,
        subprocess.SubprocessError,
    ) as exc:
        parser.exit(1, f"Cannot evaluate tracker: {exc}\n")


if __name__ == "__main__":
    main()
