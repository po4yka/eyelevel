"""Fit once, then evaluate untouched recording days with fixed settings."""

import argparse
from collections import defaultdict

from . import gaze, gaze_conditions, gaze_profile, gaze_replay, head_gaze
from .core import Array, Dataset, Source
from .files import Record
from .fixations import check_setup
from .gaze_capture import check_session
from .gaze_metrics import Geometry, Sample, Screen, score_models

type Models = tuple[Array, Array]


def validate_sessions(fit: Source, held: tuple[Source, ...], instrument: bool) -> None:
    Dataset((fit, *held))
    if not held or any(s.stream.split != "evaluator" for s in held):
        raise ValueError("supply held-out evaluator sessions")
    gaze_profile.validate_fit(fit, instrument)
    for source in held:
        gaze.measurement_metadata(source)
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
        "position": metadata.get("position"),
        "placement": metadata.get("placement"),
        "lighting": metadata.get("lighting"),
        "distance_mm": metadata.get("distanceMM"),
    }


def run(args: argparse.Namespace) -> Record:
    mode = getattr(args, "stabilize", None)
    if getattr(args, "events", False) and args.instrument:
        raise ValueError("event detection requires a personal map")
    if mode and args.instrument:
        raise ValueError("instrument evaluation must remain unsmoothed")
    if getattr(args, "expected_hash", None) is not None and not args.profile:
        raise ValueError("expected hash requires a selected profile")
    gaze_profile.timing(args)
    fit = check_session(args.fit)
    held = tuple(check_session(path) for path in args.held)
    validate_sessions(fit, held, args.instrument)
    assert fit.targets
    geometry = Geometry(*args.geometry_mm) if args.geometry_mm else None
    if geometry:
        for recorded in (fit, *held):
            geometry.check_distance(recorded.metadata)
    screen = Screen(
        (fit.targets.display["widthPixels"], fit.targets.display["heightPixels"]), geometry
    )
    layout = []
    if args.profile:
        profile = gaze_profile.load(args.profile, fit, args, layout)
    else:
        training, calibration = gaze.analyze(fit, args, layout)
        profile = gaze_profile.build(gaze_profile.binding(fit, args), training, calibration, layout)
    models = gaze_profile.models(profile)
    sessions = []
    all_samples = []
    for catalog, source in zip(args.held, held, strict=True):
        if mode or getattr(args, "events", False):
            samples, details = gaze_replay.analyze(source, args, profile, layout)
        else:
            samples, counts = gaze.analyze(source, args, layout)
            details = {"coverage": counts}
        if profile["version"] == 2:
            samples = head_gaze.restrict(samples, profile["head"])
        sessions.append(
            {
                **describe(source),
                "measured_light": gaze_conditions.lighting(source, catalog),
                **details,
                **groups(samples, models, screen, args.instrument),
            }
        )
        all_samples.extend(samples)
    return {
        "method": "head_geometry_iris_uv"
        if profile["version"] == 2
        else "fixed_head_affine_iris_uv",
        **(
            {
                "fixed_baseline": score_models(
                    gaze_profile.models(profile, "baseline"), all_samples, screen
                )
            }
            if profile["version"] == 2
            else {}
        ),
        **({"stabilization": gaze_replay.summary(all_samples, screen, mode)} if mode else {}),
        "instrument": args.instrument,
        "camera": fit.stream.camera,
        "comparison_key": gaze_conditions.comparison_key(fit, args),
        "screen_arrangement": gaze_profile.digest(
            {"corners": (fit.metadata or {}).get("screenCornersMM")}
        )
        if (fit.metadata or {}).get("screenCornersMM")
        else None,
        "geometry_mm": args.geometry_mm,
        "display_pixels": screen.pixels,
        "fit": {**describe(fit), **profile["coverage"]},
        "sessions": sessions,
        "pooled": breakdown(all_samples, models, screen, args.instrument),
    }
