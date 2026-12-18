import argparse

import numpy as np
import pytest

from eyelevel_data import direction_eval, gaze_replay
from eyelevel_data.gaze_metrics import Sample, Screen
from eyelevel_data.irises import Eye


def test_project_before_smoothing():
    eye = Eye("visible", (10, 10), quality=0.7, uv=(0.5, 0.25))
    model = np.eye(3, 2)
    expected = {"point": [0.5, 0.25], "quality": 0.7}
    assert gaze_replay.measurement(eye, model, ()) == expected
    motion = np.vstack((model, np.eye(6, 2)))
    moved = gaze_replay.measurement(eye, motion, (0.1, -0.1, 0, 0, 0, 0))
    assert moved == {"point": [0.6, 0.15], "quality": 0.7}
    assert gaze_replay.measurement(eye, motion, None) is None
    assert gaze_replay.measurement(Eye("blink", None), model, ()) is None
    with pytest.raises(ValueError, match="coverage"):
        gaze_replay.point({}, "right", expected)
    with pytest.raises(ValueError, match="coverage"):
        gaze_replay.point({"left": [0, 0]}, "left", None)
    with pytest.raises(ValueError, match="finite"):
        gaze_replay.point({"right": [0, float("inf")]}, "right", expected)


def test_filtered_metrics():
    screen = Screen((1000, 500), None)
    target = (0.5, 0.5)
    samples = [
        Sample(("test", 1), target, (target, target), stabilized=((x, 0.5), target))
        for x in (0.49, 0.51)
    ]
    samples.append(Sample(("test", 1), target, (target, None), stabilized=(target, None)))
    group = gaze_replay.summary(samples, screen, "balanced")["pooled"]
    assert group["eligible_frames"] == 3
    assert group["binocular"]["frames"] == 2
    assert group["binocular"]["screen_px"]["median"] == pytest.approx(10)
    assert group["left"]["jitter_px"]["horizontal"]["median"] == 0
    assert group["right"]["jitter_px"]["horizontal"]["median"] == pytest.approx(8.164966)
    samples.append(Sample(("test", 1), target, (None, None), stabilized=(target, None)))
    with pytest.raises(ValueError, match="eligible"):
        gaze_replay.summary(samples, screen, "steady")


def test_no_instrument_smoothing():
    with pytest.raises(ValueError, match="instrument"):
        direction_eval.run(argparse.Namespace(stabilize="steady", instrument=True))
