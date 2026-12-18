"""Verify local catalogs and identify missing recording conditions without opening a camera."""

import argparse
import json
import re
import subprocess
from collections import Counter
from datetime import date
from pathlib import Path

import numpy as np

from .core import Dataset, Source
from .coverage_plan import STARTER, Goal, plan
from .coverage_scan import Policy, Scan, scan, setup
from .files import Record, child, local, save
from .gaze_capture import ROOT, day_assignments
from .gaze_metrics import Geometry, angles
from .recorder import recordings


def catalogs(inputs: list[Path]) -> list[Path]:
    result = []
    for path in inputs:
        root = local(path)
        if root.is_file():
            result.append(root)
        else:
            result.extend(
                child(root, str(p.relative_to(root))) for p in sorted(root.rglob("catalog.json"))
            )
    return result


def sources(paths: list[Path]) -> list[Source]:
    streams = [s for path in paths for s in recordings(path).sources]
    if streams:
        Dataset(streams)
    return streams


def calendar(inputs: list[Path], streams: list[Source]) -> dict[date, str]:
    # Include explicitly named catalogs even if the recorder cannot discover them by name.
    days = {s.stream.day: s.stream.split for s in streams}
    roots = set()
    for path in inputs:
        item = local(path)
        roots.add(next(p for p in (item, *item.parents) if p.name == "data"))
    for root in sorted(roots):
        for day, split, relative in day_assignments(root):
            if days.setdefault(day, split) != split:
                raise ValueError(f"Conflicting split assignment for {day} in {relative}.")
    return days


def goals(values: list[str]) -> list[Goal]:
    selected = [Goal.parse(value) for value in values or STARTER]
    if len({(g.split, g.scenario) for g in selected}) != len(selected):
        raise ValueError("duplicate scenario goal")
    return selected


def distribution(item: Scan, geometry: Geometry | None) -> list[Record]:
    log = item.source.targets
    if not log or item.exclusions:
        return []
    inset = log.display["topInsetPoints"] / log.display["heightPoints"]
    counts = Counter(v.cell for v in item.visits if v.outcome == "correct")
    result = []
    for cell, count in counts.items():
        assert cell.target
        x, y = cell.target
        screen = (x, inset + (1 - inset) * y)
        row: Record = {"screen": screen, "pose": cell.pose, "visits": count}
        if geometry and cell.pose in ("level", "unknown"):
            row["estimated_target_deg"] = {
                side: angles(geometry.rays(np.asarray([screen]), index))[0].tolist()
                for index, side in enumerate(("right", "left"))
            }
        result.append(row)
    return result


def summaries(scans: list[Scan], geometry: Geometry | None) -> list[Record]:
    if geometry and len({setup(s.source)["setup"] for s in scans if not s.exclusions}) > 1:
        raise ValueError("use one setup for measured geometry")
    for item in scans:
        if geometry and not item.exclusions:
            geometry.check_distance(item.source.metadata)
    return [
        {**item.summary(), "fixation_positions": distribution(item, geometry)} for item in scans
    ]


def collection(path: Path, current: Scan) -> Record:
    streams = sources(catalogs([path.parent.parent]))
    days = calendar([path], streams)
    scans = [current if s.stream == current.source.stream else scan(s, Policy()) for s in streams]
    if not any(item is current for item in scans):
        raise ValueError("current catalog is missing from collection")
    result = plan(scans, goals([]), [], [], days)
    del result["setups"]
    return result


def run(args: argparse.Namespace) -> Record:
    policy = Policy(args.settle, args.timing_margin_ms / 1000, args.min_frames, args.host)
    selected = goals(args.goal)
    geometry = Geometry(*args.geometry_mm) if args.geometry_mm else None
    lights = sorted({value.strip().casefold() for value in args.lighting})
    if "" in lights or any(not re.fullmatch("[0-9a-f]{64}", k) for k in args.camera_key):
        raise ValueError("invalid lighting or camera key")
    base = ROOT / "data" / "gaze"
    paths = catalogs(args.inputs or ([base] if base.exists() else []))
    streams = sources(paths)
    days = calendar(args.inputs or ([base.parent] if base.parent.exists() else []), streams)
    scans = [scan(s, policy) for s in streams]
    result = plan(scans, selected, lights, args.camera_key, days)
    return {
        **result,
        "catalogs": len(paths),
        "sessions": summaries(scans, geometry),
        "geometry_mm": args.geometry_mm,
        "excluded_sessions": sum(bool(s.exclusions) for s in scans),
        "verified_frames": sum(s.frames for s in scans),
        "sessions_by_lighting": dict(Counter(s.lighting for s in scans if not s.exclusions)),
        "sessions_by_split": dict(Counter(s.source.stream.split for s in scans)),
        "settle": policy.settle,
        "timing_margin_ms": args.timing_margin_ms,
        "min_frames": policy.min_frames,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "inputs", nargs="*", type=Path, help="Catalogs or local roots (default data/gaze)"
    )
    parser.add_argument(
        "--goal", action="append", default=[], metavar="SPLIT:SCENARIO[:VISITS[:DAYS]]"
    )
    parser.add_argument(
        "--lighting", action="append", default=[], help="Require each light separately"
    )
    parser.add_argument(
        "--camera-key",
        action="append",
        default=[],
        help="Include an absent device by its SHA-256 key",
    )
    parser.add_argument(
        "--geometry-mm",
        type=float,
        nargs=6,
        metavar=("WIDTH", "HEIGHT", "DISTANCE", "X", "Y", "IPD"),
    )
    parser.add_argument("--min-frames", type=int, default=1)
    parser.add_argument("--settle", type=float, default=0.3)
    parser.add_argument("--timing-margin-ms", type=float, default=0)
    parser.add_argument("--host", type=Path, help="Also inspect reliability outside the final test")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--require-complete", action="store_true")
    parser.add_argument(
        "--summary", action="store_true", help="Print counts and recommendations only"
    )
    args = parser.parse_args()
    try:
        result = run(args)
        if args.output:
            save(args.output, json.dumps(result, indent=2, allow_nan=False))
        if args.summary or args.output:
            result = {k: v for k, v in result.items() if k not in ("sessions", "setups")}
        print(json.dumps(result, indent=2, allow_nan=False))
        if args.require_complete and not result["complete"]:
            parser.exit(1, "Missing recording conditions.\n")
    except (
        OSError,
        EOFError,
        ZeroDivisionError,
        KeyError,
        TypeError,
        ValueError,
        RuntimeError,
        subprocess.SubprocessError,
    ) as exc:
        parser.exit(2, f"Cannot verify coverage: {exc}\n")


if __name__ == "__main__":
    main()
