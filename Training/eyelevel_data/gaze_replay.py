"""Run the live Swift stabilizer before the fixation selector sees a frame."""

import argparse
import json
import subprocess
from collections.abc import Iterator
from dataclasses import replace

import numpy as np

from . import gaze, gaze_profile, head_gaze
from .core import Array, Frame, Source
from .files import Record, number
from .gaze_events import Events
from .gaze_metrics import Point, Sample, Screen, score_models
from .irises import Eye


def measurement(eye: Eye, model: Array, geometry: tuple[float, ...] | None) -> Record | None:
    if eye.uv is None or geometry is None:
        return None
    point = np.array((*eye.uv, 1, *geometry)) @ model
    return {"point": point.tolist(), "quality": eye.quality}


def point(output: Record, side: str, expected: Record | None) -> Point | None:
    values = output.get(side)
    if expected is None and values is None:
        return None
    if expected is None or not isinstance(values, list) or len(values) != 2:
        raise ValueError("stabilization changed eye coverage")
    return number(values[0]), number(values[1])


def replay(
    source: Source, args: argparse.Namespace, profile: Record, events: Events
) -> Iterator[Frame]:
    assert source.targets
    display = source.targets.display
    command = [
        str(args.host.resolve(strict=True)),
        "--stabilize-gaze",
        getattr(args, "stabilize", None) or "off",
        str(display["widthPixels"]),
        str(display["heightPixels"]),
    ]
    models = gaze_profile.models(profile)
    bounds = head_gaze.bounds(profile["head"]) if profile["version"] == 2 else None
    with subprocess.Popen(
        command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True
    ) as proc:
        assert proc.stdin
        assert proc.stdout
        try:
            for frame in gaze.player(source, args.host):
                right, left = frame.labels["iris_detection"]
                head = frame.labels.get("head_geometry")
                geo = (head if head_gaze.inside(head, bounds) else None) if bounds else ()
                a = measurement(right, models[0], geo)
                b = measurement(left, models[1], geo)
                packet = {
                    "time": events.timestamp(frame.index, frame.time),
                    "reset": frame.reset,
                    "right": a,
                    "left": b,
                }
                proc.stdin.write(json.dumps(packet, allow_nan=False) + "\n")
                proc.stdin.flush()
                line = proc.stdout.readline()
                if not line:
                    raise ValueError("gaze replay ended early")
                output = json.loads(line)
                if not isinstance(output, dict):
                    raise ValueError("invalid gaze replay result")
                eyes = point(output, "right", a), point(output, "left", b)
                events.observe(output["activity"], a is not None and b is not None)
                yield replace(frame, labels={**frame.labels, "stabilized": eyes})
            proc.stdin.close()
            if proc.stdout.read(1) or proc.wait() != 0:
                raise ValueError("invalid end of gaze replay")
        except BaseException:
            proc.kill()
            raise


def analyze(source: Source, args: argparse.Namespace, profile: Record, layout: list[tuple]):
    events = Events()
    enriched = replace(
        source, read=lambda: gaze.checked(replay(source, args, profile, events), layout)
    )
    samples, coverage = gaze.collect(enriched, args.settle, args.timing_margin_ms / 1000)
    return samples, {"coverage": coverage, "gaze_events": events.report()}


def summary(samples: list[Sample], screen: Screen, mode: str) -> Record:
    projected = []
    for s in samples:
        if s.stabilized is None or any(
            (a is None) != (b is None) for a, b in zip(s.eyes, s.stabilized, strict=True)
        ):
            raise ValueError("stabilization changed eligible frames")
        projected.append(replace(s, eyes=s.stabilized))
    identity = np.eye(3, 2)
    return {"mode": mode, "pooled": score_models((identity, identity), projected, screen)}
