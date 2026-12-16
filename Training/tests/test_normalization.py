from dataclasses import replace
from datetime import date
from fractions import Fraction

import numpy as np
import pytest

from eyelevel_data import Frame, Stream
from eyelevel_data.normalization import Camera, Normalization, auxiliary_warps

LENS = Camera(640, 480, 520, 510, 313, 244, -0.17, 0.035, 0.001, 0.002, -0.003)
ANCHORS = np.array([[165, 140], [304, 176]])


def test_swift_reference() -> None:
    warp = Normalization(LENS, ANCHORS)
    np.testing.assert_allclose(warp.project(ANCHORS), [[68, 64], [188, 64]], atol=1e-6)
    np.testing.assert_allclose(warp.source(np.array([83.5, 29.5])), [193.57922621, 104.91144703])
    np.testing.assert_allclose(warp.project(np.array([270, 191])), [163.22387045, 84.05214660])
    np.testing.assert_allclose(
        warp.direction(np.array([0.2, 0.4, -1])), [0.09307244, 0.18895125, -0.97756583]
    )
    points = np.array([[30, 40], [480, 310], [123, 100]])
    np.testing.assert_allclose(warp.source(warp.project(points)), points, atol=1e-6)


def test_coverage_and_orientation() -> None:
    warp = Normalization(LENS, ANCHORS)
    y, x = np.indices((480, 640))
    rgb = np.stack([x // 3, y // 2, x * 0], axis=-1).astype(np.uint8)
    crop, valid = warp.crop(rgb)
    assert valid.all()
    assert crop.shape == (128, 256, 3)
    np.testing.assert_allclose(crop[29, 83], [64, 52, 0], atol=1)
    face = Normalization(LENS, np.array([[5, 25], [100, 25]]), "face")
    crop, valid = face.crop(rgb)
    assert crop.shape == (256, 256, 3)
    assert valid.any()
    assert not valid.all()
    assert not crop[~valid].any()
    with pytest.raises(ValueError, match="full"):
        face.crop(rgb[1:])


def test_reject_invalid_geometry() -> None:
    with pytest.raises(ValueError, match="camera"):
        replace(LENS, fx=0)
    with pytest.raises(ValueError, match="separation"):
        Normalization(LENS, ANCHORS[::-1])
    with pytest.raises(ValueError, match="outside"):
        Normalization(LENS, ANCHORS - 170)
    with pytest.raises(ValueError, match="direction"):
        Normalization(LENS, ANCHORS).direction(np.zeros(3))


def _frame(index: int, offset: int = 0) -> Frame:
    stream = Stream("clip", "video", date(2026, 1, 1), "auxiliary_only", "camera")
    matrices = np.tile(np.eye(2, 3), (2, 1, 1))
    matrices[:, :, 2] = ANCHORS + offset - [47.5, 31.5]
    row = {"face": index != 2, "left_valid": True, "right_valid": True, "patch_to_frame": matrices}
    return Frame(stream, index, Fraction(index, 30), None, index == 4, (), row)


def test_sequence_preserves_loss_and_resets() -> None:
    frames = [_frame(0), _frame(1, 1), _frame(2), _frame(3, 1), _frame(4)]
    results = list(auxiliary_warps(frames, LENS))
    assert [f.index for f, _ in results] == list(range(5))
    assert results[2][1] is None
    filtered, recovered, reset = (results[i][1] for i in (1, 3, 4))
    assert filtered is not None
    assert recovered is not None
    assert reset is not None
    assert np.linalg.norm(filtered.project(ANCHORS + 1)[0] - [68, 64]) > 0.01
    np.testing.assert_allclose(recovered.project(ANCHORS + 1)[0], [68, 64])
    np.testing.assert_allclose(reset.project(ANCHORS)[0], [68, 64])


def test_bad_anchor_order_and_stream_change() -> None:
    frame = _frame(1)
    matrix = frame.labels["patch_to_frame"]
    invalid = replace(frame, labels={**frame.labels, "patch_to_frame": matrix[::-1]})
    assert next(auxiliary_warps([invalid], LENS))[1] is None
    other = replace(frame, stream=replace(frame.stream, session="other"))
    with pytest.raises(ValueError, match="new profile"):
        list(auxiliary_warps([frame, other], LENS))
