import argparse
import json
from dataclasses import replace
from pathlib import Path

import pytest
from test_gaze_pipeline import rows, stream

from eyelevel_data import direction_eval, gaze, gaze_profile, head_gaze
from eyelevel_data.gaze_capture import check_session
from eyelevel_data.gaze_metrics import Sample
from eyelevel_data.irises import with_irises

POSES = {"level": (0, 0), "left": (-0.1, 0), "right": (0.1, 0), "up": (0, -0.1), "down": (0, 0.1)}


def sweep(session: str, amplitude: float = 1.0) -> list[Sample]:
    samples = []
    for pose, (dx, dy) in POSES.items():
        x, y = dx * amplitude, dy * amplitude
        for u in (-0.4, 0, 0.4):
            for v in (-0.4, 0, 0.4):
                uv = (u / 4 - x / 3, v / 4 - y / 3)
                head = (x, 0.4 + y, 0.5, 0.5, -2.0, 0.0)
                samples.append(
                    Sample((session, len(samples)), (u + 0.5, v + 0.5), (uv, uv), pose, head)
                )
    return samples


def test_compensated_profile(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    train = stream(root, "train", 1)
    held = stream(root, "evaluator", 2)
    original = check_session(train)
    fit = replace(original, stream=replace(original.stream, intent="head"))
    monkeypatch.setattr(
        direction_eval, "check_session", lambda p: fit if p == train else check_session(p)
    )

    def analyze(source, args, layout):
        if not layout:
            layout.append(((720, 1280), 1, {}))
        if source.stream.split == "train":
            return sweep("train"), {"frames": 45, "eligible": 45, "positions": 9}
        samples = sweep("held", 0.8)
        samples[0] = replace(samples[0], head=None)
        samples[1] = replace(samples[1], head=(1, 1, 1, 1, 1, 1))
        return samples, {"frames": 45}

    monkeypatch.setattr(gaze, "analyze", analyze)
    args = argparse.Namespace(
        fit=train,
        held=[held],
        instrument=False,
        settle=0.3,
        timing_margin_ms=0,
        geometry_mm=None,
        profile=None,
    )
    direct = direction_eval.run(args)
    profile = gaze_profile.create(fit, args)
    assert profile["version"] == 2
    args.profile = root / "head.json"
    args.profile.write_text(json.dumps(profile, allow_nan=False))
    result = direction_eval.run(args)
    assert result == direct
    corrected = result["pooled"]["binocular"]
    baseline = result["fixed_baseline"]["binocular"]
    assert corrected["frames"] == baseline["frames"] == 43
    assert corrected["unverified"] == 2
    assert corrected["screen_px"]["p95"] < baseline["screen_px"]["p95"] / 10
    assert result["sessions"][0]["poses"]["level"]["binocular"]["frames"] == 7
    profile["head"]["low"][0] = 9
    args.profile.write_text(json.dumps(profile))
    with pytest.raises(ValueError, match="damaged"):
        direction_eval.run(args)


def test_head_support():
    training = sweep("calibration")
    with pytest.raises(ValueError, match="indistinguishable"):
        head_gaze.fit(sweep("still", 0), 0)
    with pytest.raises(ValueError, match="down"):
        head_gaze.fit(training[:-9], 1)
    with pytest.raises(ValueError, match="geometry"):
        head_gaze.limits([replace(s, head=None) for s in training])
    first = training[0]
    once, _ = head_gaze.fit(training, 0)
    repeated, _ = head_gaze.fit([*training, *[first] * 99], 0)
    assert repeated == pytest.approx(once)
    assert head_gaze.limits(training) == head_gaze.limits([*training, *[first] * 99])


def test_head_rows(tmp_path: Path):
    source = check_session(stream(tmp_path / "data", "train", 1))
    frame = next(iter(source.read()))
    row = json.loads(next(rows(source)))
    head = [0.1, 0.4, 0.51, 0.48, -2, 0]
    row["irises"]["head"] = head
    measured = next(with_irises([frame], [json.dumps(row)]))
    assert measured.labels["head_geometry"] == tuple(head)
    row["irises"]["head"] = [True] * 6
    with pytest.raises(ValueError, match="finite"):
        next(with_irises([frame], [json.dumps(row)]))
