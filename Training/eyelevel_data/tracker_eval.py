"""Run an independent local evaluation without access to a camera."""

import argparse
import json
import os
import subprocess
from pathlib import Path

from . import direction_eval, gaze
from .anchor_metrics import compare
from .anchor_review import label, reviewed
from .files import Record, child, local
from .gaze_capture import HOST
from .recorder import recordings
from .tracking import with_tracking


def dispatch(args: argparse.Namespace) -> Record:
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


def save(output: Path, result: str) -> None:
    destination = child(local(output.parent), output.name)
    with destination.open("x") as file:
        os.fchmod(file.fileno(), 0o600)
        file.write(result + "\n")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    review = commands.add_parser("label", help="Mark source frames before detector export")
    review.add_argument("catalog", type=Path)
    review.add_argument("--stride", type=int, default=30)
    anchors = commands.add_parser("anchors", help="Compare with manual references")
    anchors.add_argument("catalog", type=Path)
    direction = commands.add_parser("gaze", help="Fit once and score independent days")
    direction.add_argument("fit", type=Path)
    direction.add_argument("held", type=Path, nargs="+")
    direction.add_argument(
        "--instrument", action="store_true", help="Fit only on fine evaluator data"
    )
    direction.add_argument("--geometry-mm", type=float, nargs=6)
    direction.add_argument("--settle", type=float, default=0.3)
    direction.add_argument("--timing-margin-ms", type=float, default=0)
    for command in (direction, anchors):
        command.add_argument("--host", type=Path, default=HOST)
        command.add_argument("--output", type=Path, help="New JSON file under local data/")
    try:
        args = parser.parse_args()
        result = json.dumps(dispatch(args), indent=2, allow_nan=False)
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
