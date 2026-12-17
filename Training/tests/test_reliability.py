import json
from datetime import date
from fractions import Fraction
from typing import Any

import pytest

from eyelevel_data.core import Frame, Stream, Window
from eyelevel_data.reliability import prepare_reliability, with_reliability


def example() -> tuple[list[Frame], list[dict[str, Any]]]:
    stream = Stream("clip", "video", date(2026, 12, 1), "auxiliary_only", "free")
    frames = [
        Frame(stream, i, Fraction(i, 30), None, i == 0, (), {"iris_pair": False}) for i in range(4)
    ]
    points = [[68, 64], [188, 64]]
    track = {
        "phase": "acquired",
        "vision": True,
        "predicted": points,
        "measured": points,
        "crop": points,
        "offset": 0,
    }
    eye = {
        "signal": {"mean": 80, "contrast": 23, "detail": 10, "dark": 0, "bright": 0},
        "iris": "visible",
        "quality": 0.8,
        "irisValid": True,
        "faults": [],
        "warnings": [],
    }
    pair = {
        "verdict": "review",
        "faults": [],
        "warnings": ["acquiring", "blinkBaseline"],
        "right": eye,
        "left": eye,
        "blink": "acquiring",
        "coverage": 1,
        "faces": 1,
        "disagreement": 0.02,
    }
    rows = [
        {"tracking": track, "reliability": pair},
        {
            "tracking": {
                **track,
                "phase": "tracked",
                "vision": False,
                "quality": 0.9,
                "support": 10,
            },
            "reliability": {**pair, "verdict": "reliable", "warnings": [], "blink": "open"},
        },
        {
            "tracking": {"phase": "lost", "vision": False, "reason": "weak"},
            "reliability": {
                "verdict": "unreliable",
                "faults": ["trackingLoss"],
                "warnings": [],
                "blink": "unavailable",
            },
        },
    ]
    rows.insert(
        1,
        {
            **rows[1],
            "reliability": {
                **rows[1]["reliability"],
                "verdict": "review",
                "warnings": ["recovery"],
            },
        },
    )
    return frames, [
        dict(row, version=2, session="clip", camera="video", index=i, pts=i, scale=30)
        for i, row in enumerate(rows)
    ]


def test_reliability_masks():
    frames, rows = example()
    joined = list(with_reliability(frames, map(json.dumps, rows)))
    assert [f.starts_window for f in joined] == [True, False, False, True]
    assert all(not f.labels["iris_pair"] for f in joined)
    report = prepare_reliability(Window(tuple(joined[:3])))
    assert report.reliable.tolist() == [False, False, True]
    assert report.review.tolist() == [True, True, False]
    assert report.iris_valid.tolist() == [[True, True]] * 3
    lost = prepare_reliability(Window((joined[-1],)))
    assert lost.unreliable.tolist() == [True]
    assert not lost.iris_valid.any()


@pytest.mark.parametrize(
    "change",
    [
        {"verdict": "reliable"},
        {"faults": ["bad"]},
        {"right": {}},
        {"left": None},
        {"coverage": 1.1},
        {"coverage": 0},
        {"blink": "closed"},
        {"disagreement": 0.55},
        {"warnings": ["drift", "drift"]},
        {"faces": 2},
        {"disagreement": float("nan")},
    ],
)
def test_invalid_reliability(change):
    frames, rows = example()
    rows[0]["reliability"].update(change)
    with pytest.raises(ValueError, match=r"invalid|inconsistent"):
        list(with_reliability(frames, map(json.dumps, rows)))


def test_reliability_identity_and_loss():
    frames, rows = example()
    rows[-1]["reliability"]["right"] = rows[0]["reliability"]["right"]
    with pytest.raises(ValueError, match="without a crop"):
        list(with_reliability(frames, map(json.dumps, rows)))
    rows[0]["index"] = 1
    with pytest.raises(ValueError, match="mismatch"):
        list(with_reliability(frames, map(json.dumps, rows)))


def test_premature_recovery():
    frames, rows = example()
    rows[1]["reliability"] = rows[2]["reliability"]
    with pytest.raises(ValueError, match="recovery"):
        list(with_reliability(frames, map(json.dumps, rows)))


def test_iris_conflict_masks():
    frames, rows = example()
    report = rows[2]["reliability"]
    report.update(verdict="review", warnings=["eyeUncertain"])
    for side in ("right", "left"):
        report[side] = {**report[side], "irisValid": False, "warnings": ["irisConflict"]}
    joined = tuple(with_reliability(frames, map(json.dumps, rows)))
    result = prepare_reliability(Window(joined))
    assert result.review[2]
    assert not result.iris_valid[2].any()
    report["left"].update(irisValid=True, warnings=[])
    with pytest.raises(ValueError, match="binocular conflict"):
        list(with_reliability(frames, map(json.dumps, rows)))
    report["blink"] = "reopening"
    with pytest.raises(ValueError, match="reopening"):
        list(with_reliability(frames, map(json.dumps, rows)))


def test_clipped_iris_masks_only_one_eye():
    frames, rows = example()
    report = rows[2]["reliability"]
    report.update(verdict="review", warnings=["eyeUncertain"])
    report["right"] = {**report["right"], "irisValid": False, "warnings": ["clippedIris"]}
    joined = tuple(with_reliability(frames, map(json.dumps, rows)))
    result = prepare_reliability(Window(joined))
    assert result.review[2]
    assert result.iris_valid[2].tolist() == [False, True]
    report["right"].update(iris="weak", warnings=["weakIris", "clippedIris"])
    del report["right"]["quality"]
    with pytest.raises(ValueError, match="invalid clipped iris"):
        list(with_reliability(frames, map(json.dumps, rows)))


def test_iris_settling_interval():
    frames, rows = example()
    first, second = (row["reliability"] for row in rows[:2])
    first.update(blink="reopening", warnings=["acquiring", "eyeUncertain"])
    second.update(warnings=["eyeUncertain"])
    for side in ("right", "left"):
        first[side] = {**first[side], "irisValid": False, "warnings": ["irisConflict"]}
        second[side] = {**second[side], "irisValid": False, "warnings": ["settlingIris"]}
    pair = tuple(with_reliability(frames[:2], map(json.dumps, rows[:2])))
    assert not prepare_reliability(Window(pair)).iris_valid.any()
    second["left"].update(irisValid=True, warnings=[])
    with pytest.raises(ValueError, match="settling interval"):
        list(with_reliability(frames[:2], map(json.dumps, rows[:2])))
