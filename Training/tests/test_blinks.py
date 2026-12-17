import json
from datetime import date
from fractions import Fraction

import numpy as np
import pytest

from eyelevel_data.blinks import prepare_blinks, with_blinks
from eyelevel_data.core import Cadence, Frame, Stream, Window
from eyelevel_data.tracking import with_tracking


def sample():
    stream = Stream("session", "a", date(2026, 1, 1), "train", "unknown")
    frames = [
        Frame(stream, i, Fraction(i, 30), None, i == 0, (), {"blink_id": 12}) for i in range(4)
    ]
    readings = [
        {"phase": "acquiring"},
        {"phase": "closed", "closure": {"right": 0.9, "left": 0.75}},
        {
            "phase": "reopening",
            "closure": {"right": 0.1, "left": 0.2},
            "event": {"onset": 1, "peak": 1, "offset": 2, "duration": 1 / 30, "depth": 0.825},
        },
        {"phase": "unavailable"},
    ]
    rows: list[dict[str, object]] = [
        {
            "version": 2,
            "session": "session",
            "camera": "a",
            "index": i,
            "pts": 2 * i,
            "scale": 60,
            "input": "Vision",
            "reading": r,
        }
        for i, r in enumerate(readings)
    ]
    return frames, rows


def test_blink_window():
    frames, rows = sample()
    window = Window(tuple(with_blinks(frames, map(json.dumps, rows))))
    batch = prepare_blinks(window)
    assert batch.confirmed.tolist() == [False, False, True, False]
    assert batch.valid[:, 0].tolist() == [False, True, True, False]
    assert np.isnan(batch.closure[0]).all()
    np.testing.assert_allclose(batch.closure[1], [0.9, 0.75])
    assert batch.closure.dtype == np.float32
    assert window.anchor.labels["blink_id"] == 12
    assert "blink_detection" not in frames[0].labels


@pytest.mark.parametrize(
    "patch",
    [
        {"session": "wrong"},
        {"version": 1},
        {"version": 2.0},
        {"camera": "b"},
        {"scale": 0},
        {"index": True},
        {"pts": 9},
        {"input": "Stored openings"},
        {"reading": {"phase": "other"}},
        {"reading": {"phase": "open", "closure": {"right": 0, "left": float("nan")}}},
        {"reading": {"phase": "unavailable", "closure": {}}},
    ],
)
def test_invalid_blink_row(patch):
    frames, rows = sample()
    rows[1].update(patch)
    with pytest.raises(ValueError, match="blink"):
        tuple(with_blinks(frames, map(json.dumps, rows)))


def test_event_cannot_cross_loss():
    frames, rows = sample()
    rows[1]["reading"] = {"phase": "unavailable"}
    with pytest.raises(ValueError, match="interval"):
        tuple(with_blinks(frames, map(json.dumps, rows)))
    with pytest.raises(ValueError, match="shorter"):
        tuple(with_blinks(frames, map(json.dumps, rows[:1])))


@pytest.mark.parametrize("change", [{"depth": 0.9}, {"duration": 0.8}, {"duration": 0.07}])
def test_event_history(change):
    frames, rows = sample()
    reading = rows[2]["reading"]
    assert isinstance(reading, dict)
    reading["event"].update(change)
    with pytest.raises(ValueError, match="blink interval"):
        list(with_blinks(frames, map(json.dumps, rows)))


def test_join_order():
    frames, rows = sample()
    pair = [[68, 64], [188, 64]]
    first = {
        "phase": "acquired",
        "vision": True,
        "measured": pair,
        "predicted": pair,
        "crop": pair,
        "offset": 0,
    }
    lost = {"phase": "lost", "vision": False, "reason": "weak"}
    tracks = [first, lost, {**first, "phase": "reacquired"}, lost]
    lines = [
        json.dumps({**row, "tracking": track}) for row, track in zip(rows, tracks, strict=True)
    ]
    a = list(with_blinks(with_tracking(frames, lines), map(json.dumps, rows)))
    b = list(with_tracking(with_blinks(frames, map(json.dumps, rows)), lines))
    for x, y in zip(a, b, strict=True):
        assert x.labels["blink_detection"] == y.labels["blink_detection"]
        assert x.starts_window == y.starts_window
        np.testing.assert_equal(x.labels["eye_tracking"].crop, y.labels["eye_tracking"].crop)
    assert all(f.starts_window for f in a)
    assert [f.reset for f in a] == [True, False, False, False]
    assert prepare_blinks(Window(tuple(a))).confirmed[2]
    with pytest.raises(ValueError, match="duplicate JSON"):
        list(with_tracking(frames, [line.replace("{", '{"version":2,', 1) for line in lines]))


def test_causal_cadence():
    cadence = Cadence()
    assert [cadence.gap(Fraction(n, 30), False) for n in (1, 1, 2, 2, 2, 4)] == [
        False,
        False,
        True,
        False,
        False,
        True,
    ]
    assert cadence.gap(Fraction(1, 30), True)
    assert not cadence.gap(Fraction(1, 10), False)


def test_separate_depth_and_bilateral_evidence():
    frames, rows = sample()
    rows[1]["reading"] = {"phase": "closing", "closure": {"right": 0.44, "left": 0.44}}
    rows[2]["reading"] = {"phase": "closing", "closure": {"right": 0.9, "left": 0.3}}
    rows[3]["reading"] = {
        "phase": "reopening",
        "closure": {"right": 0, "left": 0},
        "event": {"onset": 1, "peak": 2, "offset": 3, "duration": 2 / 30, "depth": 0.6},
    }
    with pytest.raises(ValueError, match="blink interval"):
        list(with_blinks(frames, map(json.dumps, rows)))
