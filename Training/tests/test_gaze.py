import json
from datetime import date
from fractions import Fraction
from pathlib import Path

import numpy as np
import pytest

from eyelevel_data.core import Frame, Source, Stream
from eyelevel_data.gaze import checked, collect
from eyelevel_data.gaze_capture import check_pair, preflight
from eyelevel_data.gaze_metrics import Geometry, Sample, Screen, calibrate, evaluate
from eyelevel_data.irises import Eye
from eyelevel_data.targets import Targets


def training():
    return [
        Sample(("train", i), (x, y), ((x / 5, y / 4), (x / 6, y / 3)))
        for i, (x, y) in enumerate(((0.1, 0.1), (0.9, 0.1), (0.5, 0.9), (0.9, 0.9)))
    ]


def test_held_out_direction():
    # Right eye lies on the central normal. Its estimate misses by 100 mm at 500 mm.
    screen = Screen((2000, 1000), Geometry(500, 250, 500, -30, 0, 60))
    sample = Sample(("other", 0), (0.5, 0.5), ((0.7 / 5, 0.5 / 4), (0.5 / 6, 0.5 / 3)))
    missing = Sample(("other", 1), (0.5, 0.5), (None, None))
    result = evaluate(training(), [sample, sample, missing], screen)
    assert result["eligible_frames"] == 3
    assert result["binocular"]["coverage"] == pytest.approx(2 / 3)
    assert result["right"]["horizontal_deg"]["median"] == pytest.approx(np.degrees(np.arctan(0.2)))
    assert result["left"]["direction_deg"]["median"] == pytest.approx(0)
    assert result["binocular"]["screen_px"]["p95"] == pytest.approx(400)
    assert result["binocular"]["direction_deg"] == result["right"]["direction_deg"]
    assert result["right"]["jitter_deg"]["vertical"]["median"] == pytest.approx(0)
    json.dumps(result, allow_nan=False)


def test_missing_eye_and_pixels_only():
    sample = Sample(("test", 0), (0.5, 0.5), ((0.1, 0.125), None))
    result = evaluate(training(), [sample], Screen((100, 200), None))
    assert result["left"]["frames"] == result["binocular"]["frames"] == 0
    assert result["right"]["screen_px"]["median"] == pytest.approx(0)
    assert result["right"]["direction_deg"] is None
    assert result["binocular"]["screen_px"] is None


def test_degenerate_fit_and_leakage():
    with pytest.raises(ValueError, match="geometry"):
        Geometry(300, 200, float("nan"), 0, 0, 60)
    with pytest.raises(ValueError, match="shared"):
        evaluate(training(), training(), Screen((100, 200), None))
    with pytest.raises(ValueError, match="too few"):
        calibrate(training()[:2], 0)
    with pytest.raises(ValueError, match="both axes"):
        calibrate(
            [Sample(("t", i), s.target, ((0.1, 0.1), None)) for i, s in enumerate(training())], 0
        )
    with pytest.raises(ValueError, match="no visible"):
        evaluate(training(), [Sample(("e", 0), (0.5, 0.5), (None, None))], Screen((100, 200), None))


def test_samples_use_presentation_time_and_display_inset():
    stream = Stream("id", "cam", date.today(), "train", "unknown")
    target = {"x": 0.5, "y": 0.5, "index": 0, "orientation": "up"}
    events = [
        {"kind": "shown", "target": target},
        {"kind": "answered", "answer": "up", "target": target},
    ]
    for i, event in enumerate(events, 1):
        event.update(
            hostSeconds=i,
            timing={"presentedSeconds": i, "requestedSeconds": i, "confirmedSeconds": i},
        )
    log = Targets(
        {
            "timingSource": "metal-presented-time-v1",
            "captureTimestampsOnHostClock": True,
            "topInsetPoints": 10,
            "heightPoints": 100,
        },
        events,
    )
    eye = Eye("visible", uv=(0.1, 0.2))

    def read():
        for i, time in enumerate((10, 13, 19, 20)):
            yield Frame(
                stream,
                i,
                Fraction(time, 10),
                None,
                i == 0,
                (),
                {"iris_detection": (eye, Eye("missing"))},
            )

    rows, report = collect(Source(stream, read, log), 0.3)
    assert rows == [Sample(("id", 0), (0.5, 0.55), ((0.1, 0.2), None))] * 2
    assert report["correct"] == 1
    assert report["both_visible"] == 0


def test_bad_capture():
    stream = Stream("id", "cam", date.today(), "train", "unknown")
    frame = Frame(
        stream, 1, Fraction(1), None, True, (np.zeros((2, 2)),), {"pixelFormat": 1, "effects": {}}
    )
    with pytest.raises(ValueError, match="time gap"):
        list(checked([frame], []))
    with pytest.raises(ValueError, match="format or effects"):
        list(checked([frame], [((4, 4), 1, {})]))


def test_camera_and_disk_checks(tmp_path: Path):
    folder = tmp_path / "data"
    folder.mkdir()
    with pytest.raises(ValueError, match="format"):
        preflight(folder, "unknown", 100)
    a, b = folder / "a.json", folder / "b.json"
    a.write_text(json.dumps([{"split": "train", "camera_key": "a", "mode": "720p"}]))
    b.write_text(json.dumps([{"split": "evaluator", "camera_key": "b", "mode": "720p"}]))
    with pytest.raises(ValueError, match="camera selector"):
        check_pair(a, b)
