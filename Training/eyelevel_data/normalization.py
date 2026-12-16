"""Reference geometry for the offline player. Points use top-left pixel-edge coordinates."""

from collections.abc import Iterable, Iterator
from dataclasses import dataclass
from typing import Literal

import numpy as np

from .core import Array, Frame

type Region = Literal["eyes", "face"]


class InvalidObservationError(ValueError):
    """This frame cannot supply a transform. Preserve its position in the sequence."""


@dataclass(frozen=True, slots=True)
class Camera:
    width: int
    height: int
    fx: float
    fy: float
    cx: float
    cy: float
    k1: float = 0
    k2: float = 0
    k3: float = 0
    p1: float = 0
    p2: float = 0

    def __post_init__(self) -> None:
        values = [self.fx, self.fy, self.cx, self.cy, self.k1, self.k2, self.k3, self.p1, self.p2]
        if not np.isfinite(values).all() or min(self.width, self.height, self.fx, self.fy) <= 0:
            raise ValueError("invalid camera")
        if not (0 <= self.cx <= self.width and 0 <= self.cy <= self.height):
            raise ValueError("invalid principal point")

    @classmethod
    def estimate(cls, width: int, height: int) -> "Camera":
        focal = max(width, height)
        return cls(width, height, focal, focal, width / 2, height / 2)

    def distort(self, xy: Array) -> Array:
        r2 = np.sum(xy * xy, axis=-1, keepdims=True)
        radial = 1 + r2 * (self.k1 + r2 * (self.k2 + r2 * self.k3))
        tangent = np.array([self.p2, self.p1])
        return xy * (radial + 2 * np.sum(xy * tangent, axis=-1, keepdims=True)) + tangent * r2

    def rays(self, pixels: Array) -> Array:
        focal = np.array([self.fx, self.fy])
        goal = (np.asarray(pixels, dtype=float) - [self.cx, self.cy]) / focal
        xy = goal.copy()
        for _ in range(16):
            actual = self.distort(xy)
            residual = goal - actual
            if np.all(np.linalg.norm(residual * focal, axis=-1) < 1e-7):
                return _unit(np.concatenate([xy, np.ones_like(xy[..., :1])], axis=-1))
            columns = [(self.distort(xy + step) - actual) / 1e-6 for step in np.eye(2) * 1e-6]
            jacobian = np.stack(columns, axis=-1)
            if not np.all(np.linalg.det(jacobian) > 1e-8):
                break
            xy += np.linalg.solve(jacobian, residual[..., None])[..., 0]
        raise InvalidObservationError("invalid lens projection")


def _unit(v: Array) -> Array:
    length = np.linalg.norm(v, axis=-1, keepdims=True)
    if not np.isfinite(length).all() or np.any(length <= 0):
        raise InvalidObservationError("invalid direction")
    return v / length


def _perspective(v: Array) -> Array:
    if not np.all(v[..., 2] > 1e-8):
        raise ValueError("point behind camera")
    return v[..., :2] / v[..., 2:]


def auxiliary_anchors(frame: Frame) -> Array | None:
    """The auxiliary writer places the eye corners at patch columns 15.5 and 79.5."""
    row = frame.labels
    if frame.stream.split != "auxiliary_only" or "patch_to_frame" not in row:
        raise ValueError("expected an auxiliary frame")
    if not (row["face"] and row["right_valid"] and row["left_valid"]):
        return None
    return np.asarray(row["patch_to_frame"]) @ np.array([47.5, 31.5, 1.0])


class Normalization:
    def __init__(self, camera: Camera, anchors: Array, region: Region = "eyes"):
        if region not in ("eyes", "face"):
            raise ValueError("invalid region")
        self.camera = camera
        self.size = (256, 128 if region == "eyes" else 256)
        self.center = np.array([128, 64 if region == "eyes" else 96])
        span = 120 if region == "eyes" else 88
        anchors = np.asarray(anchors, dtype=float)
        if anchors.shape != (2, 2) or not np.isfinite(anchors).all():
            raise InvalidObservationError("invalid anchors")
        if np.any(anchors < 0) or np.any(anchors >= [camera.width, camera.height]):
            raise InvalidObservationError("anchors outside frame")
        distance = np.linalg.norm(anchors[1] - anchors[0])
        if distance < 12 or anchors[1, 0] - anchors[0, 0] <= 0.4 * distance:
            raise InvalidObservationError("invalid eye separation")
        a, b = camera.rays(anchors)
        forward, right = _unit(a + b), _unit(b - a)
        down = _unit(np.cross(forward, right))
        self.rotation = np.stack([right, down, forward])
        self.focal = float(span * np.dot(forward, a) / np.linalg.norm(b - a))
        if not self.focal > 0 or down[1] <= 0:
            raise InvalidObservationError("invalid camera rotation")

    def project(self, pixels: Array) -> Array:
        return self.center + self.focal * _perspective(self.camera.rays(pixels) @ self.rotation.T)

    def source(self, pixels: Array) -> Array:
        xy = (np.asarray(pixels) - self.center) / self.focal
        rays = np.concatenate([xy, np.ones_like(xy[..., :1])], axis=-1) @ self.rotation
        lens = self.camera
        return [lens.cx, lens.cy] + lens.distort(_perspective(rays)) * [lens.fx, lens.fy]

    def direction(self, vectors: Array) -> Array:
        return _unit(vectors) @ self.rotation.T

    def crop(self, rgb: Array) -> tuple[Array, Array]:
        """Return sRGB codes and a separate coverage mask. Do not scale model inputs here."""
        if rgb.shape != (self.camera.height, self.camera.width, 3) or rgb.dtype != np.uint8:
            raise ValueError("expected a full uint8 RGB frame for this camera")
        width, height = self.size
        grid = np.indices((height, width), dtype=float)[::-1].transpose(1, 2, 0) + 0.5
        return _sample(rgb, self.source(grid) - 0.5)


def _sample(rgb: Array, xy: Array) -> tuple[Array, Array]:
    limit = np.array([rgb.shape[1], rgb.shape[0]]) - 1
    valid = np.all((xy >= 0) & (xy <= limit), axis=-1)
    xy = np.clip(xy, 0, limit)
    low = xy.astype(np.intp)
    high = np.minimum(low + 1, limit)
    dx, dy = (xy - low).transpose(2, 0, 1)[..., None]
    x, y = low.transpose(2, 0, 1)
    u, v = high.transpose(2, 0, 1)
    top = (1 - dx) * rgb[y, x] + dx * rgb[y, u]
    bottom = (1 - dx) * rgb[v, x] + dx * rgb[v, u]
    result = np.rint(top * (1 - dy) + bottom * dy).astype(np.uint8)
    result[~valid] = 0
    return result, valid


def stabilize(previous: Array, current: Array, seconds: float) -> Array:
    """Apply the player filter to consecutive, valid frames only."""
    if not 0 < seconds <= 0.1:
        return current
    span = np.linalg.norm(previous[1] - previous[0])
    displacement = np.max(np.linalg.norm(current - previous, axis=1)) / span
    if displacement >= 0.25:
        return current
    cutoff = 3 + 8 * displacement / seconds
    weight = 1 - np.exp(-2 * np.pi * cutoff * seconds)
    return previous + weight * (current - previous)


def auxiliary_warps(
    frames: Iterable[Frame], camera: Camera, region: Region = "eyes", *, smooth: bool = True
) -> Iterator[tuple[Frame, Normalization | None]]:
    """Keep all frame identities. One camera profile applies to one stream."""
    last: Frame | None = None
    anchors = None
    for frame in frames:
        if last is not None and frame.stream != last.stream:
            raise ValueError("start a new profile for each stream")
        current = auxiliary_anchors(frame)
        warp = None
        if current is not None:
            try:
                warp = Normalization(camera, current, region)
                if (
                    smooth
                    and anchors is not None
                    and last is not None
                    and not frame.reset
                    and frame.index == last.index + 1
                ):
                    current = stabilize(anchors, current, float(frame.time - last.time))
                    warp = Normalization(camera, current, region)
            except InvalidObservationError:
                current = None
                warp = None
        yield frame, warp
        last, anchors = frame, current
