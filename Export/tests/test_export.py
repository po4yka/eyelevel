from pathlib import Path

import numpy as np
import pytest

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
        assert {(item / "version").read_text() for item in target.iterdir()} == {"first"}
    assert {(item / "version").read_text() for item in target.iterdir()} == {"second"}
    (target / "notes").write_text("keep")
    with pytest.raises(ValueError, match="unrelated"), staged_export(target) as stage:
        write_set(stage, "third")
    assert (target / "notes").read_text() == "keep"
