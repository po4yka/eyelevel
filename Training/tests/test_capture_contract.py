"""Exercise recording options, single-camera identity, and timing before device tests."""

import hashlib
import json
from dataclasses import replace
from datetime import date, datetime
from pathlib import Path
from types import SimpleNamespace
from uuid import uuid4

import pytest
from test_gaze_pipeline import KEY, stream
from test_recordings import catalog, write_stream
from test_scenarios import guided, make

from eyelevel_data import gaze_capture, recordings, scenarios
from eyelevel_data.coverage_scan import Policy, scan
from eyelevel_data.gaze_capture import Plan, Sources, check_day, check_deadline, check_session
from eyelevel_data.scenario import selected_steps


@pytest.mark.parametrize("name", ["a", "b", "c"])
def test_short_camera_name(tmp_path: Path, name: str):
    path = stream(tmp_path / "data", "train", 1)
    (path.parent / "cam").rename(path.parent / name)
    path.write_text(path.read_text().replace('"cam"', json.dumps(name)))
    source = check_session(path)
    assert source.stream.camera == KEY
    assert len(list(source.read())) == 211
    (path.parent / "session.json").write_text("{}")
    with pytest.raises(ValueError, match="complete stream group"):
        recordings(path)


def test_unbound_group_member(tmp_path: Path):
    root = tmp_path / "data"
    write_stream(root / "a")
    path = catalog(root, "a")
    with pytest.raises(ValueError, match="complete stream group"):
        recordings(path)
    (root / "a/camera.json").write_text("{}")
    with pytest.raises(ValueError, match="index checksum"):
        recordings(path)


def test_local_deadline():
    start = datetime(2026, 12, 31, 23, 59, 5)
    check_deadline(54, start)
    for duration in (55, 56):
        with pytest.raises(ValueError, match="midnight"):
            check_deadline(duration, start)


@pytest.mark.parametrize("location", [".", "recordings/old", "gaze", "other"])
def test_data_root_assignments(tmp_path: Path, location: str):
    root = tmp_path / "data"
    folder = root / location
    folder.mkdir(parents=True)
    path = folder / "catalog.json"
    day = date(2026, 10, 11)
    path.write_text(json.dumps([{"day": day.isoformat(), "split": "test"}]))
    check_day(root / "gaze", day, "test")
    with pytest.raises(ValueError, match="already belongs to test"):
        check_day(root / "gaze", day, "train")
    for invalid in (
        "[",
        '[{"day":"20261011","split":"test"}]',
        '[{"day":"2026-10-10","split":"other"}]',
    ):
        path.write_text(invalid)
        with pytest.raises(ValueError, match=r"Cannot check .*catalog.json"):
            check_day(root / "gaze", day, "test")


def test_timed_margin_preserves_capture_check(tmp_path: Path):
    source = check_session(guided(tmp_path, "eyelids"))
    policy = Policy(margin=0.2)
    visit = scan(source, policy).visits[0]
    assert visit.outcome == "completed"
    assert visit.first == pytest.approx(7 / 30)
    assert visit.last == pytest.approx(86 / 30)
    assert visit.eligible == 80
    assert scan(source, replace(policy, min_frames=81)).visits[0].outcome == "too_short"
    trimmed = replace(source, read=lambda: (f for f in source.read() if f.index >= 5))
    assert scan(trimmed, policy).visits[0].outcome == "truncated"


def test_scenario_record_options(tmp_path: Path):
    profile = tmp_path / "data/profile.json"
    profile.parent.mkdir()
    profile.write_bytes(b'{"version":1}')
    digest = hashlib.sha256(profile.read_bytes()).hexdigest()
    collection = uuid4()
    args = scenarios.command_parser().parse_args(
        [
            "record",
            "pilot",
            "--seconds",
            "45",
            "--split",
            "train",
            "--repeat-steps",
            "0,2",
            "--camera-profile",
            str(profile),
            "--zoom-setting",
            "fixed",
            "--collection-id",
            str(collection),
            "--camera-position",
            "above",
            "--record-screen",
            "--system-audio",
            "--microphone",
        ]
    )
    plan = make("pilot", 1)
    plan.update(version=2, sourceSteps=[0, 2])
    plan["steps"] = list(selected_steps(plan))
    request = scenarios.recording_plan(args, plan)
    profile.write_bytes(b'{"version":2}')
    assert request.task()[-2:] == ["--repeat-steps", "0,2"]
    assert request.options() == [
        "--camera-profile",
        str(profile.resolve()),
        "--camera-profile-sha256",
        digest,
        "--camera-position",
        "above",
        "--collection-id",
        str(collection),
        "--zoom-setting",
        "fixed",
        "--record-screen",
        "--system-audio",
        "--microphone",
    ]
    metadata = {
        "position": "above",
        "collectionID": str(collection).upper(),
        "audio": [{"source": "system"}, {"source": "microphone"}],
        "screen": {},
        "profile": '{"version":1}',
    }
    request.check(metadata)
    with pytest.raises(ValueError, match="wrong camera profile"):
        request.check({**metadata, "profile": profile.read_text()})
    with pytest.raises(ValueError, match="wrong screen or audio"):
        request.check({**metadata, "audio": []})
    assert not Plan(90, 1).options()


@pytest.mark.parametrize("selection", ["0,-1", "01", "1,1", "2,1", "10", ""])
def test_invalid_repeat_before_host(selection: str):
    args = scenarios.command_parser().parse_args(
        [
            "plan",
            "pilot",
            "--split",
            "train",
            "--repeat-steps",
            selection,
        ]
    )
    with pytest.raises(ValueError, match=r"invalid .*"):
        scenarios.run(args)


def test_selected_source_budget(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    folder = tmp_path / "data"
    folder.mkdir()
    raw = 1920 * 1080 * 3 // 2 * 30 * 10 + 2**30
    display = 1280 * 1280 * 3 // 2 * 30 * 25
    audio = 48000 * 8 * 10
    capacity = SimpleNamespace(free=raw + display + 2 * audio)
    monkeypatch.setattr(gaze_capture.shutil, "disk_usage", lambda _: capacity)
    assert gaze_capture.preflight(folder, "1920x1080", 10) == raw
    assert gaze_capture.preflight(folder, "1920x1080", 10, Sources(microphone=True)) == raw + audio
    all_sources = Sources(True, True, True)
    assert gaze_capture.preflight(folder, "1920x1080", 10, all_sources) == capacity.free
    capacity.free -= 1
    with pytest.raises(ValueError, match="insufficient disk"):
        gaze_capture.preflight(folder, "1920x1080", 10, all_sources)


@pytest.mark.parametrize("source", ["planned", "measured"])
def test_scenario_placement(source: str):
    args = scenarios.command_parser().parse_args(
        [
            "record",
            "pilot",
            "--split",
            "train",
            "--seconds",
            "45",
            "--camera-position",
            "desk",
            "--camera-placement",
            f"{source},-160,15,10,15,-1,0",
        ]
    )
    request = scenarios.recording_plan(args, make("pilot", 1))
    assert request.options() == [
        "--camera-placement",
        f"{source},-160.0,15.0,10.0,15.0,-1.0,0.0",
        "--camera-position",
        "desk",
    ]
    pose = {"source": source, "x": -160, "y": 15, "z": 10, "yaw": 15, "pitch": -1, "roll": 0}
    request.check({"position": "desk", "placement": pose})
    with pytest.raises(ValueError, match="wrong camera placement"):
        request.check({"position": "desk", "placement": {**pose, "x": 160}})
    with pytest.raises(ValueError, match="wrong camera placement"):
        request.check({"position": "desk"})
    with pytest.raises(ValueError, match="invalid camera placement"):
        replace(request, position=None)
    with pytest.raises(ValueError, match="invalid camera placement"):
        replace(request, placement={**pose, "pitch": 90})


def test_incomplete_scenario_placement():
    with pytest.raises(ValueError, match="expected camera placement"):
        gaze_capture.camera_placement("measured,1,2,3")


def test_conflicting_historical_split(tmp_path: Path):
    folder = tmp_path / "data"
    folder.mkdir()
    day = date(2026, 10, 11)
    rows = [{"day": "2026-10-10", "split": split} for split in ("evaluator", "train")]
    (folder / "catalog.json").write_text(json.dumps(rows))
    with pytest.raises(ValueError, match="Conflicting split assignment"):
        check_day(folder / "gaze", day, "train")
