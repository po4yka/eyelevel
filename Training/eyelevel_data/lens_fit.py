"""Planar pinhole calibration with zero skew and Brown-Conrady refinement."""

from dataclasses import astuple

import numpy as np

from .core import Array
from .normalization import Camera


def homography(grid: Array, points: Array) -> Array:
    """Use normalized coordinates so the SVD does not depend on the image size."""
    rows = np.column_stack((grid, np.ones(len(grid))))
    zero = np.zeros_like(rows)
    x, y = points.T
    matrix = np.vstack(
        (
            np.column_stack((rows, zero, -x[:, None] * rows)),
            np.column_stack((zero, rows, -y[:, None] * rows)),
        )
    )
    _, singular, vectors = np.linalg.svd(matrix, full_matrices=len(grid) == 4)
    if singular[7] < 1e-7 * singular[0]:
        raise ValueError("degenerate board points")
    h = vectors[-1].reshape(3, 3)
    if abs(h[2, 2]) < 1e-9:
        raise ValueError("invalid board plane")
    return h / h[2, 2]


def _constraint(a: Array, b: Array) -> Array:
    return np.array(
        [
            a[0] * b[0],
            a[1] * b[1],
            a[0] * b[2] + a[2] * b[0],
            a[1] * b[2] + a[2] * b[1],
            a[2] * b[2],
        ]
    )


def initial_camera(homographies: Array, size: tuple[int, int]) -> Camera:
    equations = []
    for h in homographies:
        a, b = h[:, 0], h[:, 1]
        equations.extend((_constraint(a, b), _constraint(a, a) - _constraint(b, b)))
    _, singular, vectors = np.linalg.svd(equations, full_matrices=False)
    if singular[-2] < singular[0] * 1e-4:
        raise ValueError("need more varied tilts of the board")
    x, y, u, v, w = vectors[-1]
    if min(abs(x), abs(y)) < 1e-9:
        raise ValueError("singular camera fit")
    scale = w - u * u / x - v * v / y
    if min(scale / x, scale / y) <= 0:
        raise ValueError("invalid camera fit")
    f = max(size)
    return Camera(
        *size,
        f * np.sqrt(scale / x),
        f * np.sqrt(scale / y),
        size[0] / 2 - f * u / x,
        size[1] / 2 - f * v / y,
    )


def pose(h: Array, lens: Camera) -> Array:
    f = max(lens.width, lens.height)
    k = (
        np.array(
            [
                [lens.fx, 0, lens.cx - lens.width / 2],
                [0, lens.fy, lens.cy - lens.height / 2],
                [0, 0, f],
            ]
        )
        / f
    )
    axes = np.linalg.solve(k, h)
    axes /= np.linalg.norm(axes[:, :2], axis=0).mean()
    a, b, t = axes.T
    u, _, vt = np.linalg.svd(np.column_stack((a, b, np.cross(a, b))))
    return np.column_stack((u @ vt, t))


def _move(poses: Array, step: Array) -> Array:
    # Exponential map of an incremental rotation. Translation is in board units.
    x, y, z = step[:, :3].T
    skew = np.zeros_like(poses[:, :, :3])
    skew[:, 0, 1], skew[:, 0, 2], skew[:, 1, 2] = -z, y, -x
    skew -= skew.transpose(0, 2, 1).copy()
    theta = np.linalg.norm(step[:, :3], axis=1)[:, None, None] / np.pi
    delta = np.eye(3) + np.sinc(theta) * skew + 0.5 * np.sinc(theta / 2) ** 2 * (skew @ skew)
    result = poses.copy()
    result[:, :, :3] = delta @ poses[:, :, :3]
    result[:, :, 3] += step[:, 3:]
    return result


def project(grid: Array, lens: Camera, poses: Array) -> Array:
    xyz = grid @ poses[:, :, :2].transpose(0, 2, 1) + poses[:, None, :, 3]
    if np.any(xyz[..., 2] <= 0):
        raise ValueError("board behind camera")
    return lens.distort(xyz[..., :2] / xyz[..., 2:]) * [lens.fx, lens.fy] + [lens.cx, lens.cy]


def _update(lens: Camera, poses: Array, step: Array) -> tuple[Camera, Array]:
    n = 6 * len(poses)
    if step.size > n:
        values = np.array(astuple(lens)[2:]) + step[n:]
        lens = Camera(lens.width, lens.height, *values)
    return lens, _move(poses, step[:n].reshape(-1, 6))


def refine(
    grid: Array, pixels: Array, lens: Camera, poses: Array, *, fit: bool
) -> tuple[Camera, Array]:
    """Damped least squares. Held-out views have only six free pose parameters each."""
    damping = 1e-3
    basis = np.eye(6 * len(poses) + (9 if fit else 0))
    predicted = project(grid, lens, poses)
    for _ in range(60):
        residual = (pixels - predicted).ravel()
        columns = [
            (project(grid, *_update(lens, poses, d * 1e-6)) - predicted).ravel() / 1e-6
            for d in basis
        ]
        jac = np.stack(columns, axis=1)
        normal = jac.T @ jac
        step = np.linalg.solve(
            normal + damping * np.diag(normal.diagonal() + 1e-9), jac.T @ residual
        )
        try:
            candidate = _update(lens, poses, step)
            trial = project(grid, *candidate)
        except ValueError:
            damping *= 10
            continue
        if np.linalg.norm(pixels - trial) < np.linalg.norm(residual):
            lens, poses = candidate
            predicted = trial
            damping = max(1e-12, damping / 3)
        else:
            damping *= 10
        if np.linalg.norm(step) < 1e-8:
            break
    errors = np.linalg.norm(predicted - pixels, axis=-1)
    return lens, np.sqrt(np.mean(errors**2, axis=1))


def solve(
    grid: Array, pixels: Array, size: tuple[int, int], train: int
) -> tuple[Camera, Array, Array]:
    normalized = (pixels - np.array(size) / 2) / max(size)
    homographies = np.stack([homography(grid, view) for view in normalized])
    lens = initial_camera(homographies[:train], size)
    poses = np.stack([pose(h, lens) for h in homographies[:train]])
    lens, residual = refine(grid, pixels[:train], lens, poses, fit=True)
    held = np.stack([pose(h, lens) for h in homographies[train:]])
    _, check = refine(grid, pixels[train:], lens, held, fit=False)
    return lens, residual, check
