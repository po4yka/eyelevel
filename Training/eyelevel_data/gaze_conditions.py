"""Describe held-out recording conditions without changing the evaluation."""

import argparse
from pathlib import Path

from .core import Source
from .files import Record, child, document, local, number
from .gaze_profile import digest


def comparison_key(fit: Source, args: argparse.Namespace) -> str:
    assert fit.targets
    assert fit.metadata
    display = fit.targets.display
    return digest(
        {
            "version": 1,
            "display": [
                display[k] for k in ("displayName", "widthPoints", "heightPoints", "topInsetPoints")
            ],
            "capture": [fit.metadata.get(k) for k in ("mode", "profile")],
            "fit": fit.stream.intent,
            "settle": float(args.settle),
            "margin": float(args.timing_margin_ms),
        }
    )


def _measurement(metrics: Record, name: str, limit: int) -> Record:
    item = metrics[name]
    count = item["count"]
    mean = number(item["mean"])
    if type(count) is not int or not 1 <= count <= limit or not 0 <= mean <= 255:
        raise ValueError("invalid brightness sample")
    return {"count": count, "mean": mean}


def lighting(source: Source, catalog: Path) -> Record | None:
    """Ignore an absent or damaged optional summary. Never infer the operator label."""
    if not source.directory:
        return None
    try:
        root = local(catalog).parent
        report = document(child(root, "lighting-report.json"), 65536)
        values = report["lighting"]
        if (
            report["version"] != 1
            or report["sessionID"] != source.stream.session
            or report["cameraKey"] != source.stream.camera
            or values["stream"] != source.directory.relative_to(root).as_posix()
        ):
            return None
        if type(values["attempts"]) is not int or not 1 <= values["attempts"] <= 2**31 - 1:
            return None
        metrics = values["metrics"]
        scene = _measurement(metrics, "scene", values["attempts"])
        face = _measurement(metrics, "face", scene["count"]) if "face" in metrics else None
        return {"scene": scene, "face": face}
    except (OSError, KeyError, ValueError, TypeError, OverflowError):
        return None
