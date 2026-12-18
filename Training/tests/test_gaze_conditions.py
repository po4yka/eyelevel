import argparse
import json
from dataclasses import replace
from pathlib import Path

import pytest
from test_gaze_pipeline import rows, stream

from eyelevel_data import direction_eval, gaze, gaze_conditions
from eyelevel_data.gaze_capture import check_session
from eyelevel_data.irises import with_irises


def test_condition_report(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    fit = stream(root, "train", 1)
    held = stream(root, "evaluator", 2)
    source = check_session(held)
    path = held.parent / "lighting-report.json"
    metrics = {"scene": {"count": 8, "mean": 120}, "face": {"count": 6, "mean": 98}}
    summary = {
        "version": 1,
        "sessionID": source.stream.session,
        "cameraKey": source.stream.camera,
        "lighting": {"stream": "cam", "attempts": 10, "metrics": metrics},
    }
    path.write_text(json.dumps(summary))
    monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
    args = argparse.Namespace(
        fit=fit,
        held=[held],
        instrument=False,
        host=None,
        settle=0.3,
        timing_margin_ms=0,
        geometry_mm=None,
        profile=None,
    )
    result = direction_eval.run(args)
    session = result["sessions"][0]
    assert session["measured_light"] == metrics
    assert session["lighting"] is None
    assert session["split"] == "evaluator"
    assert result["fit"]["split"] == "train"
    assert len(result["comparison_key"]) == 64
    summary["cameraKey"] = "other"
    path.write_text(json.dumps(summary))
    assert gaze_conditions.lighting(source, held) is None
    path.write_text("{")
    assert gaze_conditions.lighting(source, held) is None


def test_condition_identity(tmp_path: Path):
    source = check_session(stream(tmp_path / "data", "train", 1))
    metadata = dict(source.metadata or {})
    args = argparse.Namespace(settle=0.3, timing_margin_ms=0)
    key = gaze_conditions.comparison_key(source, args)
    placement = {"source": "measured", "x": 100, "y": 0, "z": 0, "yaw": 15, "pitch": 0, "roll": 0}
    metadata.update(position="right", placement=placement, lighting="desk")
    changed = replace(source, metadata=metadata)
    assert gaze_conditions.comparison_key(changed, args) == key
    assert direction_eval.describe(changed)["placement"] == placement
    assert direction_eval.describe(changed)["lighting"] == "desk"
    args.settle = 0.4
    assert gaze_conditions.comparison_key(changed, args) != key
