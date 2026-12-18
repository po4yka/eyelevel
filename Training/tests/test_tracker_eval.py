import argparse
import hashlib
import json
from dataclasses import replace
from pathlib import Path

import numpy as np
import pytest
from test_gaze_pipeline import rows, stream
from test_tracking import source

from eyelevel_data import anchor_review, direction_eval, gaze, tracker_eval
from eyelevel_data.anchor_metrics import compare
from eyelevel_data.core import Frame
from eyelevel_data.files import Record, save
from eyelevel_data.gaze_capture import check_session
from eyelevel_data.gaze_metrics import Geometry, Sample, Screen
from eyelevel_data.irises import Eye, with_irises
from eyelevel_data.tracking import with_tracking


def landmarks() -> Record:
    return {
        "right": {"state": "open", "points": [[50, 60], [80, 60], [68, 60]]},
        "left": {"state": "closed", "points": [[170, 64], [206, 64]]},
    }


def detections() -> list[Frame]:
    frames, records = source()
    eyes = Eye("visible", (71, 64)), Eye("visible", (188, 64))
    return [
        replace(
            f,
            planes=(np.zeros((130, 256), dtype=np.uint8),),
            labels={**f.labels, "iris_detection": eyes, "sha256": str(f.index)},
        )
        for f in with_tracking(frames, map(json.dumps, records))
    ]


def test_manual_error_and_recovery():
    frames = detections()
    result = compare((f, landmarks()) for f in frames)
    assert result["continuity"]["recovery_ms"]["median"] == pytest.approx(1000 / 30)
    assert result["continuity"]["availability"] == pytest.approx(5 / 6)
    assert result["right"]["anchor_px"]["median"] == 5
    assert result["right"]["anchor_eye_widths"]["p95"] == pytest.approx(1 / 6)
    assert result["right"]["anchor_eligible"] == 6
    assert result["right"]["anchor_missing"] == 1
    assert result["right"]["prediction_frames"] == 3
    assert result["right"]["iris_px"]["median"] == 5
    assert result["left"]["visible_when_closed"] == 6
    assert result["left"]["iris_px"] is None
    frames[-1] = replace(frames[-1], reset=True)
    gap = compare((f, None) for f in frames)["continuity"]
    assert gap["unresolved"] == 1
    assert gap["recoveries"] == 0


def test_review_schedule(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from contextlib import nullcontext

    class Manual:
        def review(self, _):
            return landmarks()

    monkeypatch.setattr(anchor_review, "_picker", lambda: nullcontext(Manual()))
    catalog = tmp_path / "data" / "catalog.json"
    catalog.parent.mkdir()
    catalog.touch()
    frames = detections()
    file = anchor_review.label(catalog, iter(frames), 2)
    assert file.stat().st_mode & 0o777 == 0o600
    assert compare(anchor_review.reviewed(catalog, iter(frames)))["reviewed"] == 3
    with pytest.raises(FileExistsError):
        anchor_review.label(catalog, iter(frames), 2)
    lines = file.read_text().splitlines()
    for change in [
        lines[:-1],
        [line.replace("50, 60", "51, 60") for line in lines],
        lines[:2] + lines[3:],
        [*lines, lines[-1]],
        [line.replace('"pts": 0', '"pts": 1') for line in lines],
    ]:
        file.write_text("\n".join(change) + "\n")
        with pytest.raises(ValueError, match="reference"):
            list(anchor_review.reviewed(catalog, iter(frames)))


@pytest.mark.parametrize(
    "change",
    [
        {"state": "invalid"},
        {"state": "occluded", "points": []},
        {"state": "closed", "points": [[4, 0], [1, 0]]},
        {"state": "open", "points": [[1, 0], [5, 0], [9, 0]]},
        {"state": "closed", "points": [[1, 0], [999, 0]]},
    ],
)
def test_bad_landmarks(change):
    with pytest.raises(ValueError, match=r"landmark|corner|reference|iris"):
        anchor_review.validate({**landmarks(), "right": change}, (130, 256))


@pytest.mark.parametrize("camera", [{"distanceMM": 500}, {}])
def test_multi_day(camera: Record, tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    train = stream(root, "train", 1, camera=camera)
    a = stream(root, "evaluator", 2, camera=camera)
    b = stream(root / "other", "evaluator", 3, camera=camera)
    monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
    args = argparse.Namespace(
        command="gaze",
        profile=None,
        fit=train,
        held=[a, b],
        instrument=False,
        host=None,
        settle=0.3,
        timing_margin_ms=0,
        geometry_mm=[400, 200, 500, 0, 0, 64],
    )
    result = tracker_eval.dispatch(args)
    assert result["pooled"]["eligible_fixations"] == 8
    assert len(result["sessions"]) == 2
    assert len(result["sessions"][1]["targets"]) == 4
    assert result["pooled"]["right"]["bias_px"] == pytest.approx([100, 0])
    assert result["pooled"]["right"]["jitter_px"]["vertical"]["median"] == pytest.approx(0)
    assert result["sessions"][0]["overall"]["right"]["horizontal_deg"]["median"] > 0
    json.dumps(result, allow_nan=False)
    if camera:
        args.geometry_mm = [400, 200, 900, 0, 0, 64]
        with pytest.raises(ValueError, match="geometry differs from recorded distance"):
            tracker_eval.dispatch(args)
    args.geometry_mm = None
    args.held = [a, stream(root / "moved", "evaluator", 4, camera={"distanceMM": 900})]
    with pytest.raises(ValueError, match="recorded distance"):
        tracker_eval.dispatch(args)
    args.held = [a, a]
    with pytest.raises(ValueError, match="duplicate"):
        tracker_eval.dispatch(args)
    args.held = [a]
    args.instrument = True
    with pytest.raises(ValueError, match="fine"):
        tracker_eval.dispatch(args)


def test_instrument_isolation(tmp_path: Path):
    from test_scenarios import guided

    fine = check_session(guided(tmp_path, "fine"))
    other = check_session(stream(tmp_path / "new" / "data", "evaluator", 2))
    direction_eval.validate_sessions(fine, (other,), True)
    with pytest.raises(ValueError, match="day"):
        direction_eval.validate_sessions(
            fine, (replace(other, stream=replace(other.stream, day=fine.stream.day)),), True
        )
    with pytest.raises(ValueError, match="training"):
        direction_eval.validate_sessions(fine, (other,), False)
    with pytest.raises(ValueError, match="held-out"):
        direction_eval.validate_sessions(
            fine, (replace(other, stream=replace(other.stream, split="test")),), True
        )


def test_instrument_components():
    screen = Screen((1000, 500), Geometry(400, 200, 500, 0, 0, 60))
    models = (np.eye(3, 2), np.eye(3, 2))
    sample = Sample(("s", 0), (0.5, 0.2), ((0.7, 0.2), None), "level")
    missing = Sample(("s", 1), (0.1, 0.5), (None, None), "down")
    report = direction_eval.groups([sample, sample, missing], models, screen, True)
    result = report["overall"]
    assert result["binocular"]["unverified"] == 3
    assert result["left"]["diagnostic"]["horizontal"] == "unmeasured"
    assert result["right"]["diagnostic"]["horizontal"] == "not confirmable by instrument"
    assert result["right"]["diagnostic"]["vertical_up"] == "within half budget"
    assert result["right"]["diagnostic"]["vertical_down"] == "unmeasured"
    assert report["poses"]["down"]["right"]["coverage"] == 0
    assert report["poses"]["down"]["right"]["screen_px"] is None
    json.dumps(report, allow_nan=False)


def test_private_result(tmp_path: Path):
    data = tmp_path / "data"
    data.mkdir()
    output = data / "result.json"
    save(output, "{}")
    assert output.stat().st_mode & 0o777 == 0o600
    with pytest.raises(FileExistsError):
        save(output, "{}")
    with pytest.raises(ValueError, match="local data"):
        save(tmp_path / "result.json", "{}")


def test_blind_anchor_pipeline(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    catalog = stream(tmp_path / "data", "validation", 2)
    session = check_session(catalog)
    ref = {"state": "open", "points": [[0.1, 0.2], [0.8, 0.2], [0.4, 0.2]]}
    eyes = {"right": ref, "left": {"state": "occluded"}}
    frames = list(session.read())
    start = {**anchor_review.identity(frames[0]), "eyes": eyes}
    body = "".join(json.dumps(line) + "\n" for line in ({"stride": 300}, {"reference": start}))
    end = {"end": {"frames": 211, "sha256": hashlib.sha256(body.encode()).hexdigest()}}
    anchor_review.path(catalog).write_text(body + json.dumps(end) + "\n")

    def exports(s, host, mode):
        if mode == "--check-irises":
            yield from rows(s)
        else:
            for frame in frames:
                yield json.dumps(
                    {
                        "version": 2,
                        "session": s.stream.session,
                        "camera": s.stream.camera,
                        "index": frame.index,
                        "pts": frame.index,
                        "scale": 30,
                        "tracking": {"phase": "lost", "reason": "missing", "vision": True},
                    }
                )

    monkeypatch.setattr(gaze, "detector_rows", exports)
    result = tracker_eval.dispatch(
        argparse.Namespace(command="anchors", host=None, catalog=catalog)
    )
    assert result["reviewed"] == 1
    assert result["continuity"]["lost"] == {"missing": 211}
    assert result["right"]["anchor_missing"] == 1
    assert result["left"]["visible_when_occluded"] == 1
    assert result["right"]["anchor_px"] is None
    assert result["continuity"]["first_acquisition_ms"] is None


def test_frozen_profile(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    train = stream(root, "train", 1)
    held = stream(root, "evaluator", 2)
    seen = []

    def detect(source, _host):
        seen.append(source.stream.split)
        return with_irises(source.read(), rows(source))

    monkeypatch.setattr(gaze, "player", detect)
    args = argparse.Namespace(
        command="calibrate",
        fit=train,
        held=[held],
        instrument=False,
        host=None,
        settle=0.3,
        timing_margin_ms=0,
        geometry_mm=None,
        profile=root / "profile.json",
    )
    profile = tracker_eval.dispatch(args)
    assert profile["left"]["positions"] == profile["right"]["fixations"] == 4
    save(args.profile, json.dumps(profile, allow_nan=False))
    assert args.profile.stat().st_mode & 0o777 == 0o600
    args.command = "gaze"
    report = tracker_eval.dispatch(args)
    assert seen == ["train", "evaluator"]
    assert report["pooled"]["right"]["bias_px"] == pytest.approx([100, 0])
    assert report["pooled"]["binocular"]["direction_deg"] is None
    args.settle = 0.4
    with pytest.raises(ValueError, match="profile does not match"):
        tracker_eval.dispatch(args)
    args.command = "calibrate"
    replacement = tracker_eval.dispatch(args)
    args.command = "gaze"
    args.expected_hash = hashlib.sha256(args.profile.read_bytes()).hexdigest()
    args.profile.write_text(json.dumps(replacement))
    with pytest.raises(ValueError, match="selected profile changed"):
        tracker_eval.dispatch(args)
    args.expected_hash = None
    args.settle = 0.3
    profile["right"]["matrix"][0][0] = 12
    args.profile.write_text(json.dumps(profile))
    with pytest.raises(ValueError, match="damaged gaze profile"):
        tracker_eval.dispatch(args)


def test_invalid_profile_source(tmp_path: Path):
    path = stream(tmp_path / "data", "evaluator", 1)
    args = argparse.Namespace(command="calibrate", fit=path, instrument=False)
    with pytest.raises(ValueError, match="training fixations"):
        tracker_eval.dispatch(args)


def test_profile_cli(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    root = tmp_path / "data"
    train = stream(root, "train", 1)
    held = stream(root, "evaluator", 2)
    monkeypatch.setattr(gaze, "player", lambda s, host: with_irises(s.read(), rows(s)))
    profile = root / "map.json"
    monkeypatch.setattr(
        "sys.argv", ["tracker_eval", "calibrate", str(train), "--output", str(profile)]
    )
    tracker_eval.main()
    verify = [
        "tracker_eval",
        "verify-map",
        str(train),
        "--profile",
        str(profile),
        "--expected-hash",
    ]
    digest = hashlib.sha256(profile.read_bytes()).hexdigest()
    monkeypatch.setattr("sys.argv", [*verify, digest])
    tracker_eval.main()
    for options in (["0" * 64], [digest, "--settle", "0.4"]):
        monkeypatch.setattr("sys.argv", [*verify, *options])
        with pytest.raises(SystemExit, match="1"):
            tracker_eval.main()
    for name, geometry in (
        ("pixels", []),
        ("degrees", ["--geometry-mm", "400", "200", "500", "0", "0", "64"]),
    ):
        output = root / f"{name}.json"
        monkeypatch.setattr(
            "sys.argv",
            [
                "tracker_eval",
                "gaze",
                str(train),
                str(held),
                "--profile",
                str(profile),
                "--expected-hash",
                digest,
                "--settle",
                "0.3",
                "--timing-margin-ms",
                "0.0",
                *geometry,
                "--output",
                str(output),
            ],
        )
        tracker_eval.main()
        result = json.loads(output.read_text())
        assert bool(result["pooled"]["binocular"]["direction_deg"]) == bool(geometry)
        assert result["pooled"]["binocular"]["screen_px"]["median"] == pytest.approx(100)
