from pathlib import Path

import numpy as np
import pytest

import export_proxies
from export_proxies import GRAPHS, array_type, check_state, check_types, difference, staged_export


def test_state_signal_above_noise() -> None:
    result = np.zeros(1, dtype=np.float16)
    check_state(result, result + 1, result + 3)
    for change in [0, 1, 2]:
        with pytest.raises(ValueError, match="state_in"):
            check_state(result, result + 1, result + change)


def test_invalid_outputs() -> None:
    result = np.zeros(1, dtype=np.float16)
    check_types({"out": array_type("FLOAT16")}, ("out",))
    with pytest.raises(ValueError, match="FP16"):
        check_types({"out": array_type("FLOAT32")}, ("out",))
    assert difference(result.astype(np.float32), result) == 0
    for invalid in (result.reshape(1, 1), result.astype(np.int32), result + np.nan):
        with pytest.raises(ValueError, match=r"shape or type|Non-finite"):
            difference(invalid, result)


def write_set(directory: Path, label: str) -> None:
    for name in GRAPHS:
        for suffix in ("mlpackage", "mlmodelc"):
            item = directory / f"{name}.{suffix}"
            item.mkdir()
            (item / "version").write_text(label)


def test_publish_complete_set(tmp_path: Path) -> None:
    target = tmp_path / "proxy"
    with staged_export(target) as stage:
        write_set(stage, "first")
    with pytest.raises(ValueError, match="Incomplete"), staged_export(target) as stage:
        (stage / "proxy_generator.mlpackage").mkdir()
    result = np.zeros(1, dtype=np.float16)
    with pytest.raises(ValueError, match="state_in"), staged_export(target):
        check_state(result, result, result)
    with staged_export(target) as stage:
        write_set(stage, "second")
        assert {(item / "version").read_text() for item in target.iterdir() if item.is_dir()} == {
            "first"
        }
    assert {(item / "version").read_text() for item in target.iterdir() if item.is_dir()} == {
        "second"
    }
    (target / "notes").write_text("keep")
    with pytest.raises(ValueError, match="unrelated"), staged_export(target) as stage:
        write_set(stage, "third")
    assert (target / "notes").read_text() == "keep"


@pytest.mark.parametrize("kind", ["file", "link", "nested", "modified", "unmarked"])
def test_preserve_unrelated_content(tmp_path: Path, kind: str) -> None:
    target = tmp_path / "proxy"
    with staged_export(target) as stage:
        write_set(stage, "first")
    package = target / "proxy_generator.mlpackage"
    original = package / "version"
    if kind in {"file", "link"}:
        original.unlink()
        package.rmdir()
        if kind == "link":
            package.symlink_to(tmp_path / "missing")
        else:
            package.write_text("keep")
    elif kind == "nested":
        (package / "notes").write_text("keep")
    elif kind == "modified":
        original.write_text("keep")
    else:
        (target / ".export.json").unlink()
    with pytest.raises(ValueError, match="unrelated"), staged_export(target) as stage:
        write_set(stage, "second")
    if kind == "link":
        assert package.is_symlink()
    elif kind == "file":
        assert package.read_text() == "keep"
    elif kind == "nested":
        assert (package / "notes").read_text() == "keep"
    else:
        assert original.read_text() == ("keep" if kind == "modified" else "first")


def test_dangling_target(tmp_path: Path) -> None:
    target = tmp_path / "proxy"
    target.symlink_to(tmp_path / "missing")
    with pytest.raises(ValueError, match="unrelated"), staged_export(target) as stage:
        write_set(stage, "second")
    assert target.is_symlink()


def test_concurrent_edit(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    target = tmp_path / "proxy"
    with staged_export(target) as stage:
        write_set(stage, "first")
    check = export_proxies.replaceable

    def edit_after_check(path: Path) -> bool:
        result = check(path)
        if path == target:
            (target / "notes").write_text("keep")
        return result

    monkeypatch.setattr(export_proxies, "replaceable", edit_after_check)
    with staged_export(target) as stage:
        write_set(stage, "second")
    assert (stage / "notes").read_text() == "keep"
    assert (target / "proxy_generator.mlpackage" / "version").read_text() == "second"
