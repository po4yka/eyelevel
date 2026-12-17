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
    transforms(clips)
    review(clips, "clip,0,0.04,exclude,,,replace,137,105\n")
    reviewed = prepare_eyes(next(windows(auxiliary(clips).frames(SPLIT), 3)))
    assert reviewed.direction_known.tolist() == [False, False, True]
    assert reviewed.iris_valid[0].tolist() == [False, True]
    assert np.isnan(reviewed.iris_uv[0, 0]).all()
    np.testing.assert_array_equal(reviewed.iris_uv[0, 1], [0, 0])
    np.testing.assert_array_equal(reviewed.iris_uv[2], item.iris_uv[2])
    assert reviewed.window.frames[0].labels["right_iris_u"] == 0.125
    rows[0].update(blink_candidate="True", blink_id="1")
    with path.open("w") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    seal(clips)
    with pytest.raises(ValueError, match="iris during closure"):
        list(auxiliary(clips).frames(SPLIT))


def review(root: Path, rows: str) -> None:
    path = root / "centers.csv"
    path.write_text(
        "session,frame,seconds,right_action,right_iris_x,right_iris_y,"
        "left_action,left_iris_x,left_iris_y\n" + rows
    )
    manifest = root / "manifest.json"
    entry = json.loads(manifest.read_text())[0]
    entry["files"][path.name] = hashlib.sha256(path.read_bytes()).hexdigest()
    manifest.write_text(json.dumps([entry]))


def transforms(root: Path) -> None:
    path = root / "quality.npz"
    with np.load(path) as quality:
        arrays = dict(quality)
    arrays["patch_to_frame"][:] = [[0, -2, 200], [2, 0, 10]]
    np.savez(path, **arrays)
    seal(root)


def test_review_targets(clips: Path):
    path = clips / "frames.csv"
    with path.open() as src:
        rows = list(csv.DictReader(src))
    rows[2]["blink_transition"] = "True"
    with path.open("w") as dst:
        writer = csv.DictWriter(dst, fieldnames=list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    transforms(clips)
    review(
        clips,
        "clip,0,0.04,replace,137,121,keep,153,105\n"
        "clip,2,0.11,keep,137,121,exclude,,\n"
        "clip,3,0.14,exclude,,,replace,137,105\n",
    )
    data = auxiliary(clips)
    for _ in range(2):
        frames = list(data.frames(SPLIT))
        first = prepare_eyes(next(windows(frames, 3)))
        np.testing.assert_allclose(first.iris_uv[0], [[0.125, 0], [0, -0.125]])
        assert np.isnan(first.iris_uv[1:]).all()
        assert first.iris_valid.tolist() == [[True, True], [False, False], [False, False]]
        assert frames[0].labels["right_iris_u"] is None
        assert frames[2].labels["iris_review"]["right_action"] == "keep"
        last = prepare_eyes(next(windows(frames[3:], 1)))
        assert last.valid.all()
        assert last.iris_valid.tolist() == [[False, True]]
        assert np.isnan(last.iris_uv[0, 0]).all()
        np.testing.assert_array_equal(last.iris_uv[0, 1], [0, 0])


@pytest.mark.parametrize(
    ("row", "error"),
    [
        ("other,0,0.04,exclude,,,exclude,,", "identity"),
        ("clip,9,0.04,exclude,,,exclude,,", "identity"),
        ("clip,0,0.05,exclude,,,exclude,,", "time"),
        ("clip,0,0.04,exclude,,,exclude,,\nclip,0,0.04,exclude,,,exclude,,", "identity"),
        ("clip,0,0.04,exclude,10,20,exclude,,", "action"),
        ("clip,0,0.04,replace,,,exclude,,", "action"),
        ("clip,0,0.04,keep,nan,121,exclude,,", "finite"),
        ("clip,0,0.04,keep,137,202,exclude,,", "outside"),
        ("clip,1,0.07,keep,137,121,exclude,,", "without a patch"),
    ],
)
def test_review_damage(clips: Path, row: str, error: str):
    transforms(clips)
    review(clips, row + "\n")
    with pytest.raises(ValueError, match=error):
        list(auxiliary(clips).frames(SPLIT))


def test_review_integrity(clips: Path):
    review(clips, "clip,0,0.04,keep,137,121,exclude,,\n")
    with pytest.raises(ValueError, match="singular"):
        list(auxiliary(clips).frames(SPLIT))
    (clips / "centers.csv").write_text("")
    with pytest.raises(ValueError, match="checksum"):
        list(auxiliary(clips).frames(SPLIT))
