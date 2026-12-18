"""Exercise guided sessions through the catalog, frame reader and label selector."""

import hashlib
import json
from collections import Counter
from pathlib import Path

import pytest
from test_gaze_pipeline import lines, stream

from eyelevel_data.files import Record
from eyelevel_data.fixations import fixations
from eyelevel_data.gaze_capture import Plan, check_session
from eyelevel_data.scenario import SPLITS, expected_steps, selected_steps, validate
from eyelevel_data.scenarios import check, report
from eyelevel_data.targets import Targets, targets


def make(name: str, seed: int = 2**32 - 1) -> Record:
    plan: Record = {
        "version": 1,
        "name": name,
        "split": SPLITS[name][0],
        "seed": seed,
        "rounds": 1,
    }
    plan["steps"] = list(expected_steps(plan))
    return plan


def guided(
    root: Path,
    name: str,
    seed: int = 2**32 - 1,
    day: int = 1,
    *,
    selection: list[int] | None = None,
) -> Path:
    plan = make(name, seed)
    if selection is not None:
        plan.update(version=2, sourceSteps=selection)
        plan["steps"] = list(selected_steps(plan))
    path = stream(root / "data", plan["split"], day)
    log = path.parent / "targets.jsonl"
    rows = [json.loads(line) for line in log.read_text().splitlines()]
    rows[0]["session"]["scenario"] = plan
    for i, row in enumerate(rows[1:-1]):
        event = row["event"]
        event["target"] = plan["steps"][i // 2]["target"]
        if i % 2:
            event["answer"] = event["target"]["orientation"]
    if name == "eyelids":
        rows = [*rows[:3], {"end": 2}]
        stop = rows[2]["event"]
        stop.pop("answer")
        stop.update(
            kind="completed",
            hostSeconds=3.1,
            timing={"requestedSeconds": 3.1, "presentedSeconds": 3.12, "confirmedSeconds": 3.13},
        )
    log.write_bytes(lines(rows))
    directory = path.parent / "cam"
    camera = directory / "camera.json"
    camera.write_text(
        json.dumps({**json.loads(camera.read_text()), "plannedTargets": len(plan["steps"])})
    )
    index = directory / "index.jsonl"
    body, tail = index.read_bytes().rsplit(b"\n", 2)[:2]
    end = json.loads(tail)["end"]
    digest = hashlib.sha256(log.read_bytes()).hexdigest()
    end["targetsSHA256"] = digest
    suffix = f"{end['sessionID']}\n{digest}\n".encode()
    end["indexSHA256"] = hashlib.sha256(body + b"\n" + camera.read_bytes() + suffix).hexdigest()
    index.write_bytes(body + b"\n" + lines([{"end": end}]))
    return path


def test_guided_fixations(tmp_path: Path):
    path = guided(tmp_path, "fine")
    source = check_session(path)
    assert source.stream.intent == "fine"
    observations = list(fixations(source, 0.3))
    assert {item.target_index for item in observations} == {0, 1, 2, 3}
    assert observations[0].x == 0.47
    result = check(path)
    assert not result["complete"]
    assert result["blocks"][0]["correct"] == 4
    assert result["blocks"][1]["missing"] == 9
    path.write_text(path.read_text().replace('"evaluator"', '"train"'))
    with pytest.raises(ValueError, match="scenario"):
        check(path)


def test_eyelid_interval(tmp_path: Path):
    path = guided(tmp_path, "eyelids")
    source = check_session(path)
    assert not list(fixations(source, 0))
    assert source.targets
    log = source.targets
    assert log.step(0) is None
    assert log.step(0.01) == make("eyelids")["steps"][0]
    assert log.step(3.1) is None
    assert log.shown(3.1)
    assert log.shown(3.12) is None
    assert check(path)["blocks"][0]["completed"] == 1
    file = path.parent / "targets.jsonl"
    rows = [json.loads(line) for line in file.read_text().splitlines()]
    rows[2]["event"]["hostSeconds"] = 3
    file.write_bytes(lines(rows))
    end = {
        "sessionID": source.stream.session,
        "targetsSHA256": hashlib.sha256(file.read_bytes()).hexdigest(),
    }
    with pytest.raises(ValueError, match="timed step"):
        targets(path.parent, end, 0, 7, 7)


def test_neutral_task():
    plan = make("free")
    validate(plan)
    log = Targets(
        {"scenario": plan, "timingSource": "metal-presented-time-v1"},
        [
            {
                "kind": kind,
                "hostSeconds": t,
                "timing": {"requestedSeconds": t, "presentedSeconds": t},
            }
            for kind, t in (("shown", 1), ("completed", 61))
        ],
    )
    assert log.shown(2) is None
    assert log.step(2) == plan["steps"][0]
    assert report(log, Counter({0: 1800}))["complete"]
    assert not report(log, Counter())["complete"]
    assert Plan(90, 1, scenario=plan).task() == [
        "--scenario",
        "free",
        "--split",
        "test",
        "--seed",
        "4294967295",
        "--rounds",
        "1",
    ]


@pytest.mark.parametrize("name", SPLITS)
def test_plan_integrity(name: str):
    plan = make(name)
    validate(plan)
    plan["steps"][0]["pose"] = "invalid"
    with pytest.raises(ValueError, match="scenario"):
        validate(plan)


def test_repeat_coverage(tmp_path: Path):
    from eyelevel_data.coverage_plan import Goal, matrix
    from eyelevel_data.coverage_scan import Policy, scan
    from eyelevel_data.gaze_capture import scenario_options

    path = guided(tmp_path, "grid", selection=[0, 2, 4, 17])
    result = check(path)
    assert result["complete"]
    assert result["source_steps"] == [0, 2, 4, 17]
    assert result["coverage"]["covered_cells"] == 4
    session = check_session(path)
    assert session.targets
    options = scenario_options(session.targets.display["scenario"], "--scenario")
    assert options[-2:] == ["--repeat-steps", "0,2,4,17"]
    full = matrix([scan(session, Policy())], Goal("train", "grid"), None)
    assert full["covered_cells"] == 4
    assert full["missing_cells"] > 0


@pytest.mark.parametrize("indices", [[], [True], [-1], [1, 1], [2, 1], [999]])
def test_invalid_repeat(indices: list[int]):
    plan = make("pilot")
    plan.update(version=2, sourceSteps=indices)
    with pytest.raises(ValueError, match=r"invalid scenario|expected integer"):
        validate(plan)
