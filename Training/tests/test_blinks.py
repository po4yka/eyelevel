import json
from datetime import date
from fractions import Fraction

import numpy as np
import pytest

from eyelevel_data.blinks import prepare_blinks, with_blinks
from eyelevel_data.core import Frame, Stream, Window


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
