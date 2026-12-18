"""Exercise the full catalog scan and its independent collection plan."""

import argparse
import json
from dataclasses import replace
from datetime import date
from pathlib import Path

import pytest
from test_gaze_pipeline import stream
from test_scenarios import guided

from eyelevel_data import coverage
from eyelevel_data.coverage_plan import Goal, matrix, plan, suggestion, useful_rounds
from eyelevel_data.coverage_scan import Cell, Policy, scan
from eyelevel_data.gaze_capture import check_day, check_session
from eyelevel_data.scenarios import check


def options(root: Path, *goals: str):
    return argparse.Namespace(
        inputs=[root],
        goal=list(goals),
        min_frames=1,
        geometry_mm=None,
        settle=0.3,
        timing_margin_ms=0,
        host=None,
        camera_key=[],
        lighting=[],
    )


def test_empty_and_absent(tmp_path: Path):
    root = tmp_path / "data"
    root.mkdir()
    args = options(root, "train:head", "evaluator:fine:2:2")
    args.camera_key = ["a" * 64, "b" * 64]
    result = coverage.run(args)
    assert not result["complete"]
    assert result["required_cells"] == 2 * (45 + 18)
    assert result["next"]["scenario"] == "head"
    assert result["next"]["can_record_today"]
    assert result["covered_cells"] == 0
    assert len(result["setups"]) == 2


def test_calendar_without_guided_recordings(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(coverage, "ROOT", tmp_path)
    args = options(tmp_path, "train:pilot")
    args.inputs = []
    assert coverage.run(args)["next"]["can_record_today"]
    folder = tmp_path / "data" / "recordings"
    folder.mkdir(parents=True)
    today = date.today()
    manual = folder / "catalog.json"
    manual.write_text(json.dumps([{"day": today.isoformat(), "split": "auxiliary_only"}]))
    report = coverage.run(args)
    assert report["today_split"] == "auxiliary_only"
    assert not report["next"]["can_record_today"]
    assert report["catalogs"] == report["verified_frames"] == 0
    with pytest.raises(ValueError, match="already belongs to auxiliary_only"):
        check_day(folder.parent / "gaze", today, "train")
    manual.write_text("[")
    with pytest.raises(ValueError, match="Cannot check"):
        coverage.run(args)


def test_selected_visits_and_shared_calendar(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    monkeypatch.setattr(coverage, "ROOT", tmp_path)
    root = tmp_path / "data"
    train_day = 2 if date.today() == date(2026, 1, 1) else 1
    path = guided(tmp_path, "grid", day=train_day)
    (root / "gaze").mkdir()
    path = path.parent.rename(root / "gaze" / "one") / "catalog.json"
    manual = root / "catalog.json"
    today = date.today().isoformat()
    manual.write_text(json.dumps([{"day": today, "split": "evaluator"}]))
    args = options(path, "train:grid", "evaluator:fine")
    for inputs in ([], [path], [path.parent]):
        args.inputs = inputs
        result = coverage.run(args)
        assert result["catalogs"] == 1
        assert result["covered_cells"] == 4
        assert result["today_split"] == "evaluator"
        assert result["next"]["split"] == "evaluator"
        assert result["next"]["can_record_today"]
        assert not result["actions"][1]["can_record_today"]
    report = check(path, dataset_coverage=True)["dataset_coverage"]
    assert report["today_split"] == "evaluator"
    assert report["next"]["split"] == "evaluator"
    manual.write_text(json.dumps([{"day": f"2026-01-0{train_day}", "split": "validation"}]))
    with pytest.raises(ValueError, match="Conflicting split assignment"):
        coverage.run(args)


def test_calendar_across_data_folders(tmp_path: Path):
    args = options(tmp_path, "train:grid")
    args.inputs = []
    for split in ("train", "validation"):
        root = tmp_path / split / "data"
        (root / "gaze").mkdir(parents=True)
        args.inputs.append(root / "gaze")
        (root / "catalog.json").write_text(json.dumps([{"day": "2026-01-01", "split": split}]))
    with pytest.raises(ValueError, match="Conflicting split assignment"):
        coverage.run(args)


def test_partial_grid_and_seed(tmp_path: Path):
    catalog = guided(tmp_path, "pilot")
    args = options(catalog, "train:pilot")
    result = coverage.run(args)
    assert result["coverage"] == pytest.approx(4 / 9)
    assert result["sessions"][0]["eligible_fixation_frames"] == 80
    group = result["setups"][0]["groups"][0]
    assert check(catalog)["coverage"] == group
    missing = {c["target"] for c in group["cells"] if c["missing_visits"]}
    assert len(missing) == 5
    goal = Goal("train", "pilot")

    def cost(seed):
        return sum(i for i, s in enumerate(goal.steps(seed)) if Cell.from_step(s).target in missing)

    assert cost(result["next"]["seed"]) == min(cost(i) for i in range(1, 33))
    args.min_frames = 21
    assert coverage.run(args)["covered_cells"] == 0
    args.min_frames = 20
    args.timing_margin_ms = 50
    assert coverage.run(args)["sessions"][0]["outcomes"]["too_short"] == 4


def test_union_and_day_quota(tmp_path: Path):
    root = tmp_path / "data"
    for seed in range(6):
        guided(root / str(seed), "pilot", seed)
    result = coverage.run(options(root, "train:pilot"))
    assert result["complete"]
    assert result["coverage"] == 1
    assert result["next"] is None
    assert result["catalogs"] == 6
    args = options(root, "train:pilot:2:2")
    assert coverage.run(args)["covered_cells"] == 0
    for seed in range(6):
        guided(root / f"second-{seed}", "pilot", seed, 2)
    assert coverage.run(args)["complete"]


def test_timed_and_lighting(tmp_path: Path):
    catalog = guided(tmp_path, "eyelids")
    source = check_session(catalog)
    measured = scan(
        replace(source, metadata={**(source.metadata or {}), "lighting": "Day"}), Policy()
    )
    goal = Goal("train", "eyelids")
    report = plan([measured], [goal], ["day", "lamp"], [], {})
    assert report["covered_cells"] == 1
    assert report["required_cells"] == 90
    assert measured.summary()["eligible_fixation_frames"] == 0
    assert measured.summary()["timed_seconds"] == pytest.approx(91 / 30)
    truncated = scan(
        replace(source, read=lambda: (f for f in source.read() if f.index < 30)), Policy()
    )
    assert truncated.visits[0].outcome == "truncated"
    assert matrix([truncated], goal, None)["covered_cells"] == 0


def test_exclusions_and_setup(tmp_path: Path):
    catalog = guided(tmp_path, "grid")
    source = check_session(catalog)
    observed = scan(source, Policy())
    goal = Goal("train", "grid")
    for invalid in [
        replace(source, dropped=1),
        replace(source, metadata={**(source.metadata or {}), "changes": 1}),
        replace(source, metadata={**(source.metadata or {}), "synthetic": True}),
    ]:
        rejected = scan(invalid, Policy())
        assert rejected.exclusions
        assert not matrix([rejected], goal, None)["covered_cells"]
    other = replace(source, metadata={**(source.metadata or {}), "profile": "other"})
    result = plan([observed, scan(other, Policy())], [goal], [], [], {})
    assert len(result["setups"]) == 2
    assert result["covered_cells"] == 8


def test_reject_duplicate_and_shared_day(tmp_path: Path):
    root = tmp_path / "data"
    a = stream(root, "train", 1)
    with pytest.raises(ValueError, match="duplicate stream"):
        coverage.sources([a, a])
    b = stream(root, "validation", 1)
    with pytest.raises(ValueError, match="day shared"):
        coverage.sources([a, b])
    with pytest.raises(ValueError, match="already belongs"):
        check_day(root, date(2026, 1, 1), "test")


def test_corruption_fails_closed(tmp_path: Path):
    catalog = guided(tmp_path, "pilot")
    pixels = catalog.parent / "cam" / "frames.bin"
    pixels.write_bytes(b"x" + pixels.read_bytes()[1:])
    with pytest.raises(ValueError, match="checksum"):
        coverage.run(options(catalog, "train:pilot"))


@pytest.mark.parametrize(
    "goal", ["train:fine", "train:head:1:2", "test:pilot:0", "train", "train:foo"]
)
def test_bad_goal(goal):
    with pytest.raises(ValueError, match=r"expected|require"):
        Goal.parse(goal)


def test_cli(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture):
    catalog = guided(tmp_path, "pilot")
    output = catalog.parent / "results.json"
    monkeypatch.setattr(
        "sys.argv",
        [
            "coverage",
            str(catalog),
            "--goal",
            "train:pilot",
            "--output",
            str(output),
            "--require-complete",
        ],
    )
    with pytest.raises(SystemExit) as exc:
        coverage.main()
    assert exc.value.code == 1
    assert json.loads(capsys.readouterr().out)["next"]["missing_cells"] == 5
    assert json.loads(output.read_text())["setups"][0]["groups"][0]["covered_cells"] == 4
    assert output.stat().st_mode & 0o777 == 0o600


def test_unguided_angles(tmp_path: Path):
    args = options(stream(tmp_path / "data", "train", 1), "train:grid")
    args.geometry_mm = [400, 200, 500, 0, 0, 64]
    result = coverage.run(args)
    session = result["sessions"][0]
    assert session["credited_visits"] == result["covered_cells"] == 0
    positions = session["fixation_positions"]
    assert len(positions) == 4
    angles = positions[-1]["estimated_target_deg"]
    assert angles["right"][0] == pytest.approx(-angles["left"][0])
    assert angles["right"][0] != 0


def test_mixed_day_quota():
    group = matrix([], Goal("train", "grid", 4, 2), None)
    today = "2026-12-17"
    for cell in group["cells"]:
        cell.update(days=[today], missing_days=1, missing_visits=0)
    assert not suggestion(group, today, None)["can_record_today"]
    cell = group["cells"][0]
    assert useful_rounds(cell, today) == 0
    assert useful_rounds(cell, "2026-12-18") == 1
    cell["missing_visits"] = 3
    action = suggestion(group, today, None)
    assert action["can_record_today"]
    assert action["rounds"] == 2
    assert suggestion(group, "2026-12-18", None)["rounds"] == 3
    assert not suggestion(group, today, "test")["can_record_today"]


def test_collection_and_day_priority(tmp_path: Path):
    path = guided(tmp_path, "grid")
    assert check(path, dataset_coverage=True)["dataset_coverage"]["covered_cells"] == 4
    source = check_session(path)
    observed = scan(replace(source, stream=replace(source.stream, day=date.today())), Policy())
    days = coverage.calendar([], [observed.source])
    result = plan([observed], [Goal("evaluator", "fine"), Goal("train", "grid")], [], [], days)
    assert result["next"]["split"] == "train"
    assert not result["actions"][1]["can_record_today"]


def test_quality_is_independent(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    from test_reliability import example

    source = check_session(guided(tmp_path, "pilot"))
    _, rows = example()

    def lost(s, host, flag):
        assert s.stream.split == "train"
        assert flag == "--check-reliability"
        for frame in s.read():
            yield json.dumps(
                dict(
                    rows[-1],
                    session=s.stream.session,
                    camera=s.stream.camera,
                    index=frame.index,
                    pts=frame.time.numerator,
                    scale=frame.time.denominator,
                )
            )

    monkeypatch.setattr("eyelevel_data.coverage_scan.detector_rows", lost)
    observed = scan(source, Policy(host=tmp_path))
    assert observed.quality["unreliable"] == observed.frames
    assert matrix([observed], Goal("train", "pilot"), None)["covered_cells"] == 4
    final = replace(source, stream=replace(source.stream, split="test"))
    assert not scan(final, Policy(host=tmp_path)).quality


def test_collection_positions_and_lights(tmp_path: Path):
    source = check_session(guided(tmp_path, "head", selection=[0, 9, 18, 27]))
    scans = []
    for position in ("front", "above"):
        for lighting in ("day", "lamp"):
            metadata = {**(source.metadata or {}), "position": position, "lighting": lighting}
            scans.append(scan(replace(source, metadata=metadata), Policy()))
    result = plan(scans, [Goal("train", "head")], ["day", "lamp"], [], {})
    assert {setup["position"] for setup in result["setups"]} == {"front", "above"}
    assert result["required_cells"] == 180
    assert result["covered_cells"] == 16
    for setup in result["setups"]:
        assert {group["lighting"] for group in setup["groups"]} == {"day", "lamp"}
        for group in setup["groups"]:
            assert group["covered_cells"] == 4
            assert all(c["visits"] <= 1 for c in group["cells"])


def test_spatial_profiles(tmp_path: Path):
    source = check_session(guided(tmp_path, "head", selection=[0, 9, 18, 27]))
    pose = {"source": "planned", "x": 161, "y": 0, "z": 0, "yaw": -15, "pitch": 0, "roll": 0}
    scans = []
    for placement in (pose, {**pose, "yaw": -10}, {**pose, "source": "measured"}):
        metadata = {**(source.metadata or {}), "position": "side", "placement": placement}
        scans.append(scan(replace(source, metadata=metadata), Policy()))
    farther = {**(source.metadata or {}), "position": "side", "placement": pose, "distanceMM": 800}
    scans.append(scan(replace(source, metadata=farther), Policy()))
    result = plan(scans, [Goal("train", "head")], [], [], {})
    assert len(result["setups"]) == 4
    assert any(item["distance_mm"] == 800 for item in result["setups"])
    assert all(item["placement"]["x"] == 161 for item in result["setups"])
    assert all(not item["screen_measured"] for item in result["setups"])
    assert result["next"]["placement"]["source"] in ("planned", "measured")
