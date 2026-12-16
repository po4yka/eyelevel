"""Personal calibration for one eye. All angles use degrees in the same convention."""

from dataclasses import dataclass
from math import isfinite, nan

import numpy as np

from .core import Array


@dataclass(frozen=True, slots=True)
class LidCalibration:
    gaze: Array
    pitch: Array
    opening: Array
    floor: float
    hold_seconds: float

    def __post_init__(self) -> None:
        for axis in (self.gaze, self.pitch):
            if (
                axis.ndim != 1
                or axis.size < 2
                or not np.isfinite(axis).all()
                or not (axis[1:] > axis[:-1]).all()
            ):
                raise ValueError("expected increasing calibration angles")
        if (
            self.opening.shape != (self.pitch.size, self.gaze.size)
            or not ((self.opening >= 0) & (self.opening <= 1)).all()
            or not 0 < self.floor <= 1
            or not isfinite(self.hold_seconds)
            or self.hold_seconds < 0
        ):
            raise ValueError("invalid eyelid calibration")

    def expected(self, gaze: float, pitch: float) -> float:
        if (
            not self.gaze[0] <= gaze <= self.gaze[-1]
            or not self.pitch[0] <= pitch <= self.pitch[-1]
        ):
            return nan
        values = [np.interp(gaze, self.gaze, row) for row in self.opening]
        return float(np.interp(pitch, self.pitch, values))


@dataclass(frozen=True, slots=True)
class LidSample:
    opening: float
    gaze: float  # Use NaN when the iris is hidden.
    pitch: float
    blink_probability: float


@dataclass(slots=True)
class LidControl:
    calibration: LidCalibration
    _last_gaze: float = nan
    _last_visible: float = -np.inf
    _previous: float = -np.inf

    def update(self, seconds: float, sample: LidSample, *, reset: bool = False) -> float:
        """Return NaN for an invalid control. Reset at every stream discontinuity."""
        if not isfinite(seconds):
            raise ValueError("invalid sample time")
        if reset or seconds <= self._previous:
            self._last_visible = -np.inf
        self._previous = seconds
        probability = sample.blink_probability
        if not 0 <= probability <= 1 or not 0 <= sample.opening <= 1:
            self._last_visible = -np.inf
            return nan
        if isfinite(sample.gaze) and probability < 0.5:
            self._last_visible = seconds
            self._last_gaze = sample.gaze
        if seconds - self._last_visible > self.calibration.hold_seconds:
            return nan
        expected = self.calibration.expected(self._last_gaze, sample.pitch)
        if not isfinite(expected):
            return nan
        if expected < self.calibration.floor:
            return probability
        return max(0.0, 1 - sample.opening / expected)
