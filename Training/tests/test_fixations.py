from dataclasses import replace
from datetime import date
from fractions import Fraction

import pytest

from eyelevel_data.core import Dataset, Frame, Source, Stream
from eyelevel_data.fixations import coverage, fixations, partition
from eyelevel_data.targets import Targets


def source(day=1, split="train", camera="camera", clock=True, width=1920):
    stream = Stream(str(day), camera, date(2026, 1, day), split, "unknown")
    display = {
        "displayName": "main",
        "widthPixels": width,
        "heightPixels": 1080,
        "widthPoints": 960,
        "heightPoints": 540,
        "topInsetPoints": 0,
        "timingSource": "metal-presented-time-v1",
        "captureTimestampsOnHostClock": clock,
    }
    target = {"index": 0, "x": 0.5, "y": 0.5, "orientation": "up"}
    events = [
        {"kind": "shown", "target": target},
        {"kind": "answered", "target": target, "answer": "up"},
        {"kind": "shown", "target": target},
        {"kind": "answered", "target": target, "answer": "left"},
    ]
    for t, event in enumerate(events, 10):
        event.update(
            hostSeconds=t,
            timing={"presentedSeconds": t, "requestedSeconds": t, "confirmedSeconds": t},
        )
    log = Targets(display, events)

    def read():
        for i, t in enumerate([100, 102, 103, 109, 110, 124, 130]):
            yield Frame(stream, i, Fraction(t, 10), None, i == 0, (), {})

    return Source(stream, read, log)


def test_target_intervals():
    s = source()
    assert [f.frame.index for f in fixations(s, 0.3)] == [2, 3]
    assert coverage((s,), 0.3) == {"sessions": 1, "frames": 2, "positions": 1}
    with pytest.raises(ValueError, match="no eligible"):
        coverage((s,), 1)
    with pytest.raises(ValueError, match="settling"):
        list(fixations(s, float("nan")))


def test_independent_sessions():
    train = source()
    evaluation = source(2, "evaluator")
    assert partition(Dataset([train, evaluation, source(3, "test")])) == ((train,), (evaluation,))
    for invalid in (
        source(2, "auxiliary_only"),
        source(2, "evaluator", "other"),
        source(2, "evaluator", clock=False),
        source(2, "evaluator", width=900),
        replace(evaluation, targets=None),
    ):
        with pytest.raises(ValueError, match=r"missing|mismatch|shared clock"):
            partition(Dataset([train, invalid]))
    with pytest.raises(ValueError, match="day shared"):
        Dataset(
            [train, replace(evaluation, stream=replace(evaluation.stream, day=train.stream.day))]
        )


def test_camera_placement_binding():
    pose = {"source": "measured", "x": 20, "y": 0, "z": 2, "yaw": -5, "pitch": 0, "roll": 1}
    metadata = {"position": "side", "placement": pose}
    train = replace(source(), metadata=metadata)
    evaluation = replace(source(2, "evaluator"), metadata=metadata)
    assert partition(Dataset([train, evaluation])) == ((train,), (evaluation,))
    for different in (
        {"position": "side"},
        {**metadata, "position": "other"},
        {**metadata, "placement": {**pose, "roll": 2}},
        {**metadata, "placement": {**pose, "source": "planned"}},
    ):
        with pytest.raises(ValueError, match="arrangement mismatch"):
            partition(Dataset([train, replace(evaluation, metadata=different)]))
