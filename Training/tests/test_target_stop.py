"""Check strict stop boundaries with delayed camera delivery and display confirmation."""

import hashlib
import json
from pathlib import Path
from uuid import uuid4

import pytest
from test_gaze_pipeline import lines, target_log

from eyelevel_data.files import Record
from eyelevel_data.targets import targets


def stopped(session: str, cutoff: float = 6.08) -> list[Record]:
    rows = [json.loads(line) for line in target_log(session).splitlines()]
    stop = rows[-2]["event"]
    stop.pop("answer")
    stop.update(kind="ended", captureCutoffSeconds=cutoff, hostSeconds=6.09)
    stop["timing"] = {"requestedSeconds": 6.1, "presentedSeconds": 6.11, "confirmedSeconds": 6.12}
    return rows


def read(folder: Path, rows: list[Record], last: float, arrival: float):
    raw = lines(rows)
    (folder / "targets.jsonl").write_bytes(raw)
    end = {
        "sessionID": rows[0]["session"]["sessionID"],
        "targetsSHA256": hashlib.sha256(raw).hexdigest(),
    }
    return targets(folder, end, 0, last, arrival)


@pytest.mark.parametrize(("cutoff", "last", "arrival"), [(6.08, 6.009, 6.07), (6.005, 5.92, 6.0)])
def test_terminal_cutoff(tmp_path: Path, cutoff: float, last: float, arrival: float):
    rows = stopped(str(uuid4()).upper(), cutoff)
    log = read(tmp_path, rows, last, arrival)
    assert log is not None
    assert log.events[-1]["kind"] == "ended"
    assert log.fixation_index(4.5, 0.3, 0) == 2
    assert log.fixation_index(last, 0.3, 0) is None
    assert log.active(last) is None


@pytest.mark.parametrize(
    "fault", ["absent", "arrival", "early", "late", "answered", "shown", "prior"]
)
def test_invalid_terminal_cutoff(tmp_path: Path, fault: str):
    rows = stopped(str(uuid4()).upper())
    stop = rows[-2]["event"]
    match fault:
        case "absent":
            del stop["captureCutoffSeconds"]
        case "arrival":
            stop["captureCutoffSeconds"] = 6.07
        case "early":
            stop["captureCutoffSeconds"] = 6
        case "late":
            stop["captureCutoffSeconds"] = 6.2
        case "answered":
            stop.update(kind="answered", answer="left")
        case "shown":
            rows[-3]["event"]["captureCutoffSeconds"] = 6
        case "prior":
            rows[2]["event"]["captureCutoffSeconds"] = 0.5
    with pytest.raises(ValueError, match=r"cutoff|outside capture"):
        read(tmp_path, rows, 6.009, 6.07)


@pytest.mark.parametrize("kind", ["answered", "interrupted"])
def test_early_removal(tmp_path: Path, kind: str):
    rows = stopped(str(uuid4()).upper())
    stop = rows[-2]["event"]
    stop.update(kind=kind, hostSeconds=6.04)
    if kind == "answered":
        stop["answer"] = "left"
    log = read(tmp_path, rows, 6.009, 6.07)
    assert log is not None
    assert log.events[-1] == stop
    assert log.fixation_index(4.5, 0.3, 0) == 2
    assert log.fixation_index(6.02, 0, 0) is None
    with pytest.raises(ValueError, match="invalid target cutoff"):
        read(tmp_path, rows, 6.01, 6.07)
    stop["captureCutoffSeconds"] = 6.04
    with pytest.raises(ValueError, match="invalid target cutoff"):
        read(tmp_path, rows, 6.009, 6.03)
