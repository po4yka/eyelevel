import csv
import hashlib
import json
from datetime import date
from fractions import Fraction
from pathlib import Path

import numpy as np
import pytest

from eyelevel_data import auxiliary, batches, prepare_eyes, windows

SPLIT = "auxiliary_only"


def label(i: int, tick: int) -> dict[str, object]:
    row: dict[str, object] = {
        "frame": i,
        "pts": tick,
        "time_s": tick / 100,
        "face": i != 1,
        "gap_before": i == 3,
        "horizontal": "unknown",
        "vertical": "unknown",
        "blink_id": 0,
    }
    for key in (
        "blink_candidate",
        "sustained_narrow",
        "blink_transition",
        "both_open",
        "iris_pair",
        "pose_in_range",
        "eyes_disagree",
        "pixel_check",
        "isolated_direction",
        "near_reference",
        "camera_candidate",
    ):
        row[key] = False
    for side in ("right", "left"):
        row[side + "_valid"] = i != 1
        row[side + "_state"] = "uncertain" if i != 1 else "unknown"
        row[side + "_iris_reliable"] = False
        for k in ("x", "y", "u", "v", "diameter_px"):
            row[side + "_iris_" + k] = ""
    return row


def seal(root: Path) -> None:
    """Store the checksums of the current derived files, as a valid new export does."""
    path = root / "manifest.json"
    entry = json.loads(path.read_text())[0]
    names = ("frames.csv", "eyes.npy", "quality.npz", "mesh.npz")
    entry["files"] = {n: hashlib.sha256((root / n).read_bytes()).hexdigest() for n in names}
    path.write_text(json.dumps([entry]))


@pytest.fixture
def clips(tmp_path: Path) -> Path:
    root = tmp_path / "data"
    root.mkdir()
    movie = root / "clip.mov"
    movie.write_bytes(b"source identity")
    digest = hashlib.sha256(movie.read_bytes()).hexdigest()
    entry = {
        "path": movie.name,
        "id": "clip",
        "sha256": digest,
        "split": SPLIT,
        "intent": "free",
        "group_day": "20260101",
        "time_base": "1/100",
    }
    ticks = [4, 7, 11, 14, 17, 20, 50, 53, 56]
    eyes = np.full((len(ticks), 2, 64, 96), 255, dtype=np.uint8)
    eyes[1] = 0
    np.save(root / "eyes.npy", eyes)
    np.savez(
        root / "quality.npz",
        pts=ticks,
        valid=eyes.any(axis=(2, 3)),
        patch_to_frame=np.zeros((len(ticks), 2, 2, 3)),
    )
    np.savez(root / "mesh.npz", pts=ticks)
    with (root / "frames.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=list(label(0, 0)))
        writer.writeheader()
        writer.writerows(label(i, v) for i, v in enumerate(ticks))
    (root / "manifest.json").write_text(json.dumps([entry]))
    seal(root)
    return root


def test_sequences(clips: Path):
    dataset = auxiliary(clips)
    frames = list(dataset.frames(SPLIT, session="clip", day=date(2026, 1, 1)))
    assert [f.index for f in frames if f.reset] == [0, 3, 6]
    assert frames[2].delta == Fraction(4, 100)
    assert frames[6].delta == Fraction(30, 100)
    samples = list(windows(frames, 2))
    assert [s.anchor.index for s in samples] == [1, 2, 4, 5, 7, 8]
    assert [s.anchor.index for s in windows(frames, 2, 2)] == [1, 4, 7]
    assert not list(windows(frames, 4))
    packed = list(batches(windows(frames, 3), 2, prepare_eyes))
    assert [len(b) for b in packed] == [2, 1]
    first = packed[0][0]
    assert first.luma.shape == (3, 2, 64, 96)
    assert first.luma.dtype == np.float32
    assert first.luma[0].min() == 1
    assert first.luma[1].max() == 0
    assert not first.valid[1].any()
    assert np.isnan(first.iris_uv).all()
    assert not first.direction_known.any()
    np.testing.assert_allclose(first.seconds, [-0.07, -0.04, 0])
    assert samples[0].rng(1).random() == samples[0].rng(1).random()
    assert samples[0].rng(1, 1).random() != samples[0].rng(1).random()
    with pytest.raises(ValueError, match="no matching"):
        list(dataset.frames("train"))


@pytest.mark.parametrize(("length", "stride"), [(0, 1), (1, 0), (-1, 1)])
def test_invalid_window(length: int, stride: int):
    with pytest.raises(ValueError, match="positive"):
        list(windows([], length, stride))


@pytest.mark.parametrize(
    "damage",
    ["digest", "derived", "files", "mask", "ticks", "shape", "truncated", "promotion", "path"],
)
def test_damage(clips: Path, damage: str):
    if damage == "digest":
        (clips / "clip.mov").write_bytes(b"changed")
    elif damage == "derived":
        # Valid content with other pixels: only the checksum can detect it.
        a = np.load(clips / "eyes.npy", mmap_mode="r+")
        a[0] = 7
        a.flush()
    elif damage in ("mask", "ticks", "shape", "truncated"):
        if damage == "mask":
            a = np.load(clips / "eyes.npy", mmap_mode="r+")
            a[1] = 42
            a.flush()
        elif damage == "ticks":
            np.savez(clips / "mesh.npz", pts=[1, 2])
        elif damage == "shape":
            np.save(clips / "eyes.npy", np.zeros(1))
        else:
            path = clips / "frames.csv"
            path.write_text("\n".join(path.read_text().splitlines()[:-1]))
        seal(clips)
    else:
        path = clips / "manifest.json"
        entry = json.loads(path.read_text())[0]
        changes = {
            "files": {"files": {"eyes.npy": entry["files"]["eyes.npy"]}},
            "promotion": {"split": "train"},
            "path": {"path": "../clip.mov"},
        }
        entry.update(changes[damage])
        path.write_text(json.dumps([entry]))
    errors = {
        "digest": "clip.mov checksum",
        "derived": "eyes.npy checksum",
        "files": "clip files",
        "mask": "pixels",
        "ticks": "timestamps",
        "shape": "eye array",
        "truncated": "shorter",
        "promotion": "assignment",
        "path": "dataset path",
    }
    with pytest.raises(ValueError, match=errors[damage]):
        list(auxiliary(clips).frames(SPLIT))


def test_shared_directory(clips: Path):
    (clips / "other.mov").write_bytes(b"second")
    path = clips / "manifest.json"
    first = json.loads(path.read_text())[0]
    digest = hashlib.sha256(b"second").hexdigest()
    second = first | {"path": "other.mov", "id": "other", "sha256": digest}
    path.write_text(json.dumps([first, second]))
    with pytest.raises(ValueError, match="duplicate clip"):
        auxiliary(clips)


def test_iris_and_blink_masks(clips: Path):
    path = clips / "frames.csv"
    with path.open() as f:
        rows = list(csv.DictReader(f))
    for row in rows[:1] + rows[2:3]:
        for key in ("iris_pair", "pose_in_range", "both_open", "pixel_check", "near_reference"):
            row[key] = "True"
        row.update(horizontal="near", vertical="near")
        for i, side in enumerate(("right", "left")):
            row[side + "_iris_reliable"] = "True"
            row[side + "_state"] = "open_candidate"
            for k in ("x", "y", "u", "v", "diameter_px"):
                row[side + "_iris_" + k] = str(0.125 * (i + 1))
    with path.open("w") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    seal(clips)
    item = prepare_eyes(next(windows(auxiliary(clips).frames(SPLIT), 3)))
    np.testing.assert_array_equal(item.direction_known, [True, False, True])
    np.testing.assert_allclose(item.iris_uv[0], [[0.125, 0.125], [0.25, 0.25]])
    assert np.isnan(item.iris_uv[1]).all()
    assert not item.window.anchor.labels["camera_candidate"]
    rows[0].update(blink_candidate="True", blink_id="1")
    with path.open("w") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    seal(clips)
    with pytest.raises(ValueError, match="iris during closure"):
        list(auxiliary(clips).frames(SPLIT))
