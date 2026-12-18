"""Read local metadata without following paths outside the data root."""

import hashlib
import json
import math
import os
from collections.abc import Iterator
from pathlib import Path
from typing import Any

type Record = dict[str, Any]


def local(path: Path) -> Path:
    root = path.resolve(strict=True)
    cloud = (
        "cloudstorage",
        "mobile documents",
        "dropbox",
        "onedrive",
        "google drive",
        "icloud drive",
    )
    if "data" not in root.parts or any(p.lower().startswith(cloud) for p in root.parts):
        raise ValueError("expected a local data directory")
    return root


def child(root: Path, name: str) -> Path:
    path = root / name
    if Path(name).is_absolute() or ".." in Path(name).parts or path.resolve() != path:
        raise ValueError("invalid dataset path")
    return path


def _unique(pairs: list[tuple[str, Any]]) -> Record:
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate JSON field")
    return result


def document(path: Path, limit: int = 1 << 20, *, expected_hash: str | None = None) -> Any:
    with path.open("rb") as src:
        raw = src.read(limit + 1)
    if len(raw) > limit:
        raise ValueError("metadata too large")
    if expected_hash is not None and hashlib.sha256(raw).hexdigest() != expected_hash:
        raise ValueError("selected profile changed")
    return json.loads(raw, object_pairs_hook=_unique)


def records(path: Path, limit: int = 1 << 20) -> Iterator[tuple[bytes, str, Any]]:
    with path.open("rb") as src:
        while raw := src.readline(limit + 1):
            if not raw.endswith(b"\n"):
                raise ValueError("incomplete or oversized line")
            data = json.loads(raw, object_pairs_hook=_unique)
            if not isinstance(data, dict) or len(data) != 1:
                raise ValueError("expected one record per line")
            key, value = data.popitem()
            yield raw, key, value


def integer(value: Any) -> int:
    if type(value) is not int:
        raise ValueError("expected integer")
    return value


def number(value: Any) -> float:
    if type(value) not in (float, int) or not math.isfinite(value):
        raise ValueError("expected finite number")
    return float(value)


def detector_row(line: str, kind: str) -> Record:
    row = json.loads(line, object_pairs_hook=_unique)
    if not isinstance(row, dict) or type(row.get("version")) is not int or row["version"] != 2:
        raise ValueError(f"invalid {kind} version")
    return row


def save(output: Path, result: str) -> None:
    destination = child(local(output.parent), output.name)
    with destination.open("x") as file:
        os.fchmod(file.fileno(), 0o600)
        file.write(result + "\n")
