import json
import struct
from dataclasses import replace
from datetime import date
from fractions import Fraction

import numpy as np
import pytest

from eyelevel_data.core import Frame, Stream, Window
from eyelevel_data.irises import Eye, _eye, _packet, evaluate, prepare_irises, with_irises


def frame():
    stream = Stream("local", "video", date(2026, 1, 1), "auxiliary_only", "free")
    labels = {
        "right_valid": True,
        "face": True,
        "left_valid": False,
        "right_opening_ratio": 0.25,
        "left_opening_ratio": None,
        "blink_candidate": False,
        "right_iris_reliable": True,
        "left_iris_reliable": False,
        "right_iris_x": 100,
        "right_iris_y": 72,
        "right_iris_diameter_px": 40,
    }
    patches = np.zeros((2, 64, 96), np.uint8)
    patches[0, 0, 0] = 30
    return Frame(stream, 3, Fraction(1, 10), None, False, (patches,), labels)


def test_packet_excludes_labels():
    item = frame()
    packet = _packet(item, True)
    assert struct.unpack("<dff?", packet[:17]) == (0.1, 0.25, -1, True)
    assert len(packet) == 17 + 2 * 96 * 64
    assert packet[17] == 30
    labels = {**item.labels, "blink_candidate": True, "right_iris_x": -1}
    assert packet == _packet(replace(item, labels=labels), True)
    with pytest.raises(ValueError, match="layout"):
        _packet(replace(item, planes=(np.zeros((2, 64, 96)),)), False)
    del labels["left_opening_ratio"]
    with pytest.raises(ValueError, match="opening ratio"):
        _packet(replace(item, labels=labels), True)


def test_project_and_mask():
    item = frame()
    matrix = np.array([[0, -2, 163], [2, 0, -19]])
    fit = {"x": 47.5, "y": 31.5, "radius": 12, "quality": 0.6}
    visible = _eye({"state": "visible", "fit": fit, "raw": {**fit, "x": 49.5}}, matrix)
    missing = _eye({"state": "weak"}, matrix)
    observed = replace(item, labels={**item.labels, "iris_detection": (visible, missing)})
    result = prepare_irises(Window((observed,)))
    assert result.valid.tolist() == [[True, False]]
    np.testing.assert_allclose(result.xy[0, 0], [100, 76])
    np.testing.assert_allclose(result.uv[0, 0], [0, 0])
    np.testing.assert_allclose(result.raw_uv[0, 0], [2 / 64, 0])
    assert result.radius[0, 0] == 24
    assert np.isnan(result.xy[0, 1]).all()
    assert np.isnan(result.motion).all()
    stats = evaluate([observed])
    assert stats["reference"] == stats["matched"] == 1
    assert stats["error_diameters_p50_p90"] == [0.1, 0.1]


def test_missing_reference_denominator():
    item = frame()
    eyes = Eye("blink"), Eye("missing")
    stats = evaluate([replace(item, labels={**item.labels, "iris_detection": eyes})])
    assert stats["matched"] == 0
    assert stats["reference"] == 1
    assert stats["error_diameters_p50_p90"] is None


def test_invalid_iris_reply():
    matrix = np.eye(2, 3)
    with pytest.raises(ValueError, match="state"):
        _eye({"state": "blink", "fit": {}}, matrix)
    with pytest.raises(ValueError, match="fit"):
        _eye({"state": "visible", "fit": {"x": np.nan, "y": 0}}, matrix)


def test_player_iris_rows():
    fit = {"x": 47.5, "y": 31.5, "radius": 12, "quality": 0.6}
    right = {
        "reading": {"state": "visible", "raw": fit, "fit": fit},
        "center": [100, 76],
        "radius": 24,
    }
    pair = {"phase": "open", "right": right, "left": {"reading": {"state": "weak"}}}
    row = {
        "version": 2,
        "session": "local",
        "camera": "video",
        "index": 3,
        "pts": 1,
        "scale": 10,
        "irises": pair,
    }
    joined = tuple(with_irises([frame()], [json.dumps(row)]))
    result = prepare_irises(Window(joined))
    np.testing.assert_allclose(result.xy[0, 0], [100, 76])
    assert result.valid.tolist() == [[True, False]]
    for change in ({"session": "other"}, {"irises": {**pair, "phase": "closed"}}):
        with pytest.raises(ValueError, match=r"mismatch|closure"):
            list(with_irises([frame()], [json.dumps({**row, **change})]))
