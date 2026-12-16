import json
from datetime import date
from fractions import Fraction

import numpy as np
import pytest

from eyelevel_data.core import Frame, Stream, Window, windows
from eyelevel_data.tracking import prepare_tracking, with_tracking


def source():
    stream = Stream("clip", "video", date(2026, 12, 1), "auxiliary_only", "free")
    frames = [
        Frame(stream, i, Fraction(i, 30), None, i == 0, (), {"blink_id": 7}) for i in range(6)
    ]
    pair = [[68, 64], [188, 64]]
    initial = {
        "phase": "acquired",
        "vision": True,
        "measured": pair,
        "predicted": pair,
        "crop": pair,
        "offset": 0,
    }
    tracked = {**initial, "phase": "tracked", "vision": True, "quality": 0.85, "support": 9}
    records = [
        initial,
        tracked,
        {**tracked, "vision": False},
        {**tracked, "phase": "corrected", "vision": False, "referenceIndex": 1, "drift": 0.02},
        {"phase": "lost", "vision": False, "reason": "weak"},
        {**initial, "phase": "reacquired"},
    ]
    rows: list[dict[str, object]] = [
        {
            "version": 2,
            "session": "clip",
            "camera": "video",
            "index": i,
            "pts": 2 * i,
            "scale": 60,
            "tracking": t,
        }
        for i, t in enumerate(records)
    ]
    return frames, rows


def test_tracking_windows():
    frames, rows = source()
    joined = list(with_tracking(frames, map(json.dumps, rows)))
    assert [f.starts_window for f in joined] == [True, False, False, False, True, True]
    assert [w.anchor.index for w in windows(joined, 2)] == [1, 2, 3]
    sample = prepare_tracking(Window(tuple(joined[:4])))
    assert sample.tracks[3].reference == 1
    assert sample.quality[1] == pytest.approx(0.85)
    assert np.isnan(sample.quality[0])
    np.testing.assert_array_equal(sample.crop[1], [[68, 64], [188, 64]])
    lost = prepare_tracking(Window((joined[4],)))
    assert not lost.valid.any()
    assert np.isnan(lost.measured).all()
    assert joined[4].labels["blink_id"] == 7
    assert "eye_tracking" not in frames[4].labels


@pytest.mark.parametrize(
    "change",
    [
        {"session": "other"},
        {"camera": "a"},
        {"pts": 5},
        {"index": True},
        {"scale": 0},
    ],
)
def test_tracking_identity(change):
    frames, rows = source()
    rows[1].update(change)
    with pytest.raises(ValueError, match="mismatch"):
        list(with_tracking(frames, map(json.dumps, rows)))


@pytest.mark.parametrize(
    ("index", "change"),
    [
        (0, {"crop": [[0, 0], [256, 0]]}),
        (0, {"offset": 220}),
        (1, {"offset": 5}),
        (1, {"support": 1}),
        (3, {"drift": 0.9}),
        (1, {"support": False}),
        (1, {"quality": float("nan")}),
        (2, {"predicted": [[5, 4], [2, 3]]}),
        (3, {"referenceIndex": 3}),
        (3, {"referenceIndex": 2}),
        (4, {"measured": [[1, 2], [3, 4]]}),
        (5, {"phase": "tracked", "support": 6, "quality": 1}),
    ],
)
def test_invalid_track(index, change):
    frames, rows = source()
    record = rows[index]["tracking"]
    assert isinstance(record, dict)
    record.update(change)
    with pytest.raises(ValueError, match=r"invalid|outside"):
        list(with_tracking(frames, map(json.dumps, rows)))


def test_truncated_track():
    frames, rows = source()
    with pytest.raises(ValueError, match="shorter"):
        list(with_tracking(frames, map(json.dumps, rows[:-1])))
