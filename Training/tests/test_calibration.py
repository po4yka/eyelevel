"""Test physical lens recovery with known synthetic rotations and unmirrored pixels."""

import numpy as np
import pytest

from eyelevel_data.calibration import board, corners, fit
from eyelevel_data.camera import profile_camera
from eyelevel_data.core import Array
from eyelevel_data.normalization import Camera

SPEC = {
    "columns": 9,
    "rows": 6,
    "squareMM": 25,
    "trainViews": 6,
    "views": [{"frame": i} for i in range(8)],
}
MODE = {"width": 1280, "height": 720, "zoom": "fixed", "effects": {}, "cameraKey": "a" * 64}
LENS = Camera(1280, 720, 965, 950, 627, 355, -0.12, 0.04, -0.002, 0.001, 0.002)


def views() -> Array:
    result = []
    for i, (a, b) in enumerate(
        (
            (0.2, 0.3),
            (-0.3, 0.1),
            (0.5, -0.23),
            (-0.1, 0.48),
            (0.13, -0.4),
            (-0.45, -0.31),
            (0.42, 0.41),
            (-0.34, -0.38),
        )
    ):
        x, y = board(SPEC).T
        u = x * np.cos(a) + y * np.sin(a) * np.sin(b) + (-1) ** i * 0.23
        v = y * np.cos(b) + (i % 3 - 1) * 0.09
        z = 1.4 + y * np.cos(a) * np.sin(b) - x * np.sin(a)
        result.append(LENS.distort(np.column_stack((u / z, v / z))) * [965, 950] + [627, 355])
    return np.stack(result)


def test_calibration_accuracy():
    points = views()
    profile = fit(SPEC, MODE, points, 0.01)
    lens = profile_camera(profile, MODE)
    assert lens.fx == pytest.approx(965, abs=0.001)
    assert lens.cy == pytest.approx(355, abs=0.001)
    assert lens.k1 == pytest.approx(-0.12, abs=0.0001)
    assert lens.p1 == pytest.approx(0.001, abs=0.00001)
    assert profile["heldOutRMS"] < 0.001
    with pytest.raises(ValueError, match="mismatch"):
        profile_camera(profile, {**MODE, "zoom": "2x"})
    points[-1, 1] += 8
    with pytest.raises(ValueError, match="RMS"):
        fit(SPEC, MODE, points, 0.2)


def test_degenerate_calibration():
    points = views()
    points[1] = points[0]
    with pytest.raises(ValueError, match="duplicate"):
        fit(SPEC, MODE, points, 1)
    points = np.stack([board(SPEC) * 500 + [500 + i, 400] for i in range(8)])
    with pytest.raises(ValueError, match="varied tilts"):
        fit(SPEC, MODE, points, 1)


def test_board_refinement():
    y, x = np.indices((320, 480))
    pattern = ((x // 40 + y // 40) % 2) * 220
    expected = board(SPEC) * 360 + [240, 140]
    marks = expected[[0, 8, -1, -9]] + [2, -1.5]
    np.testing.assert_allclose(corners(pattern, board(SPEC), marks), expected, atol=0.02)
    with pytest.raises(ValueError, match="distinct corner"):
        corners(np.zeros_like(pattern), board(SPEC), marks)


def test_screen_light_is_not_lens_geometry():
    profile = fit(SPEC, MODE, views(), 0.01)
    lens = profile_camera(profile, {**MODE, "effects": {"edgeLight": True}})
    assert lens.fx == pytest.approx(965, abs=0.001)
    with pytest.raises(ValueError, match="mismatch"):
        profile_camera(profile, {**MODE, "effects": {"portrait": True}})
