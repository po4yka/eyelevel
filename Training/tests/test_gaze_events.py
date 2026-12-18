import argparse
from fractions import Fraction

import pytest

from eyelevel_data import direction_eval
from eyelevel_data.gaze_events import Events


def test_event_stream():
    events = Events()
    for i in range(8):
        elapsed = events.timestamp(i, Fraction(36000) + Fraction(i, 30))
        assert elapsed == pytest.approx(i / 30)
        if i < 3:
            events.observe({"phase": "acquiring"}, True)
        elif i <= 4:
            events.observe(
                {
                    "phase": "fixation",
                    "event": {
                        "kind": "fixation",
                        "first": 0,
                        "last": i,
                        "start": 0,
                        "end": elapsed,
                    },
                },
                True,
            )
        elif i == 5:
            events.observe({"phase": "moving"}, True)
        elif i == 6:
            events.observe(
                {
                    "phase": "saccade",
                    "event": {
                        "kind": "saccade",
                        "first": 4,
                        "last": 5,
                        "start": 4 / 30,
                        "end": 5 / 30,
                    },
                },
                True,
            )
        else:
            events.observe({"phase": "unavailable"}, False)
    report = events.report()
    assert report["frames"] == 8
    assert report["paired"] == 7
    assert [(e["kind"], e["first"], e["last"]) for e in report["items"]] == [
        ("fixation", 0, 4),
        ("saccade", 4, 5),
    ]


def test_reject_inconsistent_activity():
    events = Events()
    events.timestamp(0, Fraction(100))
    with pytest.raises(ValueError, match="out-of-order"):
        events.timestamp(2, Fraction(101))
    with pytest.raises(ValueError, match="binocular"):
        events.observe({"phase": "moving"}, False)
    with pytest.raises(ValueError, match="match the frame"):
        events.observe(
            {
                "phase": "fixation",
                "event": {
                    "kind": "fixation",
                    "first": 0,
                    "last": 1,
                    "start": 0,
                    "end": 0.1,
                },
            },
            True,
        )
    with pytest.raises(ValueError, match="personal map"):
        direction_eval.run(argparse.Namespace(events=True, instrument=True))


def test_trace_before_display_filter():
    events = Events()
    eye = {"point": [1.2, 0.3], "quality": 0.85}
    for i, left in enumerate([eye, None]):
        time = events.timestamp(i, Fraction(40 + i, 25))
        events.sample(
            {"time": time, "reset": i == 0, "right": eye, "left": left},
            {"phase": "acquiring" if left else "unavailable"},
        )
    report = events.report()
    assert report["paired"] == 1
    assert report["trace"] == [
        {"time": 0, "reset": True, "right": [1.2, 0.3], "left": [1.2, 0.3]},
        {"time": 0.04, "reset": False, "right": [1.2, 0.3], "left": None},
    ]
