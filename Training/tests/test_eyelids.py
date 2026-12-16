from math import isnan, nan

import numpy as np
import pytest

from eyelevel_data.eyelids import LidCalibration, LidControl, LidSample


def control():
    calibration = LidCalibration(
        np.array([-20, 0, 20]),
        np.array([-10, 10]),
        np.array([[0.04, 0.2, 0.3], [0.06, 0.3, 0.4]]),
        floor=0.08,
        hold_seconds=0.15,
    )
    return LidControl(calibration)


def test_downward_gaze():
    eye = control()
    assert eye.update(0, LidSample(0.25, 0, 0, 0)) == 0
    assert eye.update(0.03, LidSample(0.15, -10, 0, 0)) == pytest.approx(0)
    assert eye.update(0.06, LidSample(0.01, -20, 0, 0.12)) == 0.12
    assert isnan(eye.update(0.09, LidSample(0.05, -30, 0, 0)))
    assert isnan(eye.update(0.12, LidSample(0.05, 0, 11, 0)))


def test_hold_then_invalidate():
    eye = control()
    hidden = LidSample(0.02, nan, 0, 0.9)
    assert isnan(eye.update(0, hidden))
    assert eye.update(0.03, LidSample(0.35, 0, 0, 0)) == 0
    assert eye.update(0.06, LidSample(0.05, -20, 0, 0.9)) == pytest.approx(0.8)
    assert eye.update(0.09, hidden) == pytest.approx(0.92)
    assert isnan(eye.update(0.19, hidden))
    eye.update(0.22, LidSample(0.25, 0, 0, 0))
    assert isnan(eye.update(0.25, hidden, reset=True))


def test_invalid_grid():
    with pytest.raises(ValueError, match="angles"):
        LidCalibration(np.array([0, 0]), np.arange(2), np.ones((2, 2)), 0.1, 0.2)
