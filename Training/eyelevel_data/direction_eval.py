"""Fit once, then evaluate untouched recording days with fixed settings."""

import argparse
from collections import defaultdict

from . import gaze
from .core import Array, Dataset, Source
from .files import Record
from .fixations import check_setup
from .gaze_capture import check_session
from .gaze_metrics import Geometry, Sample, Screen, calibrate, score_models

type Models = tuple[Array, Array]


def validate_sessions(fit: Source, held: tuple[Source, ...], instrument: bool) -> None:
    Dataset((fit, *held))
    if not held or any(s.stream.split != "evaluator" for s in held):
        raise ValueError("supply held-out evaluator sessions")
    if any(not s.metadata or s.metadata["synthetic"] for s in (fit, *held)):
        raise ValueError("expected independent physical recording metadata")
    if instrument:
        if (
            fit.stream.split != "evaluator"
            or not fit.targets
            or fit.targets.display.get("scenario", {}).get("name") != "fine"
        ):
            raise ValueError("fit the instrument on a dedicated fine evaluator session")
    elif fit.stream.split != "train" or fit.stream.intent not in ("pilot", "grid", "unknown"):
        raise ValueError("expected fixed-head training fixations")
    check_setup((fit,), held)


def component_check(eye: Record) -> Record:
    # REQUIREMENTS 4.2: compare the instrument with half of each component budget.
    jitter = eye.get("jitter_deg", {})
    metrics = {
        "horizontal": (eye["horizontal_deg"], 1, 2),
        "vertical_up": (eye.get("vertical_up_deg"), 1, 2),
        "vertical_down": (eye.get("vertical_down_deg"), 1.5, 3),
        "jitter_horizontal": (jitter.get("horizontal"), 0.25, None),
        "jitter_vertical": (jitter.get("vertical"), 0.25, None),
    }
    result = {}
    for name, (values, median, p95) in metrics.items():
        if not values:
            result[name] = "unmeasured"
        elif values["median"] > median or (p95 is not None and values["p95"] > p95):
            result[name] = "not confirmable by instrument"
        else:
            result[name] = "within half budget"
    return result


def breakdown(samples: list[Sample], models: Models, screen: Screen, instrument: bool) -> Record:
    result = score_models(models, samples, screen)
    if instrument:
        for side in ("right", "left"):
            result[side]["diagnostic"] = component_check(result[side])
    return result


def groups(samples: list[Sample], models: Models, screen: Screen, instrument: bool) -> Record:
    poses: dict[str, list[Sample]] = defaultdict(list)
    targets: dict[tuple[float, float], list[Sample]] = defaultdict(list)
    fixations: dict[tuple[str, int], list[Sample]] = defaultdict(list)
    for item in samples:
        poses[item.pose].append(item)
        targets[item.target].append(item)
        fixations[item.key].append(item)
    return {
        "overall": breakdown(samples, models, screen, instrument),
        "poses": {
            key: breakdown(group, models, screen, instrument) for key, group in poses.items()
        },
        "targets": [
            {"target": key, **breakdown(group, models, screen, instrument)}
            for key, group in sorted(targets.items())
        ],
        "fixations": [
            {
                "index": key[1],
                "target": group[0].target,
                "pose": group[0].pose,
                "binocular": score_models(models, group, screen)["binocular"],
            }
            for key, group in fixations.items()
        ],
    }


def describe(source: Source) -> Record:
    metadata = source.metadata or {}
    return {
        "session": source.stream.session,
        "day": source.stream.day.isoformat(),
        "scenario": source.stream.intent,
        "split": source.stream.split,
        "lighting": metadata.get("lighting"),
        "distance_mm": metadata.get("distanceMM"),
    }


def run(args: argparse.Namespace) -> Record:
    if not 0 <= args.settle < 5 or not 0 <= args.timing_margin_ms < (5 - args.settle) * 500:
        raise ValueError("invalid fixation timing")
    fit = check_session(args.fit)
    held = tuple(check_session(path) for path in args.held)
    validate_sessions(fit, held, args.instrument)
    assert fit.targets
    display = fit.targets.display
    geometry = Geometry(*args.geometry_mm) if args.geometry_mm else None
    screen = Screen((display["widthPixels"], display["heightPixels"]), geometry)
    layout = []
    training, calibration = gaze.analyze(fit, args, layout)
    models = calibrate(training, 0), calibrate(training, 1)
    sessions = []
    all_samples = []
    for source in held:
        samples, coverage = gaze.analyze(source, args, layout)
        sessions.append(
            {
                **describe(source),
                "coverage": coverage,
                **groups(samples, models, screen, args.instrument),
            }
        )
        all_samples.extend(samples)
    return {
        "method": "fixed_head_affine_iris_uv",
        "instrument": args.instrument,
        "camera": fit.stream.camera,
        "geometry_mm": args.geometry_mm,
        "display_pixels": screen.pixels,
        "fit": {**describe(fit), **calibration},
        "sessions": sessions,
        "pooled": breakdown(all_samples, models, screen, args.instrument),
    }
