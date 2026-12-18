from argparse import Namespace
from datetime import date

import pytest

from eyelevel_data import gaze
from eyelevel_data.core import Source, Stream
from eyelevel_data.fixation_review import review
from eyelevel_data.gaze_metrics import Sample


def visit(index: int, x: float, pose: str = "center", session: str = "one"):
    return Sample((session, index), (0.5, 0.5), ((x, 0), None), pose)


def test_repeated_iris_review():
    # One long fixation has the same weight as each short visit.
    first = [visit(0, 0), visit(1, 0.125)]
    other = [visit(3, 0.8, "left"), visit(4, 0.8, session="two")]
    samples = first + [visit(2, 0.5)] * 20 + other
    accepted, report = review(samples, 0.125)
    assert accepted == first + other
    assert report["compared"] == 3
    assert report["manual_review"] == [
        {"session": "one", "target_index": 2, "deviation_uv": {"right": 0.375}}
    ]
    assert len(samples) == 24
    for limit in [0, -1, float("nan"), float("inf")]:
        with pytest.raises(ValueError, match="iris deviation"):
            review(samples, limit)


@pytest.mark.parametrize("split", ["train", "evaluator", "validation", "test"])
def test_only_training_visits_are_filtered(split: str, monkeypatch: pytest.MonkeyPatch):
    samples = [visit(0, 0), visit(1, 0), visit(2, 0.5)]
    monkeypatch.setattr(gaze, "collect", lambda *_: (samples, {"eligible": 3}))
    source = Source(Stream("one", "cam", date.today(), split, "grid"), lambda: iter(()))
    args = Namespace(settle=0.3, timing_margin_ms=0, max_iris_deviation=0.1)
    accepted, report = gaze.analyze(source, args, [])
    assert report["eligible"] == 3
    if split == "train":
        assert accepted == samples[:2]
        assert report["iris_review"]["retained_fixations"] == 2
    else:
        assert accepted == samples
        assert "iris_review" not in report
