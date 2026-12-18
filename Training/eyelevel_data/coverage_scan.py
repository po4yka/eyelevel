"""Count independently labelled visits while verifying each camera stream."""

import hashlib
import json
from collections import Counter
from dataclasses import dataclass, field
from pathlib import Path

from .core import Frame, Source
from .files import Record
from .gaze import detector_rows
from .reliability import Reliability, with_reliability


@dataclass(frozen=True)
class Policy:
    settle: float = 0.3
    margin: float = 0
    min_frames: int = 1
    host: Path | None = None

    def __post_init__(self):
        if (
            not 0 <= self.settle < 5
            or not 0 <= self.margin < (5 - self.settle) / 2
            or self.min_frames < 1
        ):
            raise ValueError("invalid timing or minimum frame count")


@dataclass(frozen=True)
class Cell:
    task: str
    pose: str
    target: tuple[float, float] | None

    @classmethod
    def from_step(cls, step: Record):
        point = None
        if step["task"] in ("fixate", "blink", "open", "squint"):
            point = (round(step["target"]["x"], 10), round(step["target"]["y"], 10))
        return cls(step["task"], step["pose"], point)


@dataclass
class Visit:
    cell: Cell
    outcome: str
    frames: int = 0
    eligible: int = 0
    first: float | None = None
    last: float | None = None
    quality: Counter[str] = field(default_factory=Counter)
    first_active: float | None = None
    last_active: float | None = None

    def observe(self, t: float, eligible: bool) -> None:
        self.frames += 1
        if self.first_active is None:
            self.first_active = t
        self.last_active = t
        if eligible:
            if self.first is None:
                self.first = t
            self.last = t
            self.eligible += 1

    @property
    def seconds(self) -> float:
        return (self.last or 0) - (self.first or 0)


def _visits(source: Source) -> list[Visit]:
    log = source.targets
    if not log:
        return []
    plan = log.display.get("scenario")
    steps = (
        plan["steps"]
        if plan
        else [
            {"task": "fixate", "pose": "unknown", "target": event["target"]}
            for event in log.events[::2]
        ]
    )
    result = []
    for index, step in enumerate(steps):
        outcome = "missing"
        if 2 * index < len(log.events):
            end = log.events[2 * index + 1]
            outcome = end["kind"]
            if outcome == "answered":
                outcome = "correct" if end["answer"] == end["target"]["orientation"] else "wrong"
        result.append(Visit(Cell.from_step(step), outcome))
    return result


def setup(source: Source) -> Record:
    metadata = source.metadata or {}
    display = source.targets.display if source.targets else {}
    mode = metadata.get("mode", {})
    geometry = {
        k: display.get(k)
        for k in (
            "displayName",
            "widthPoints",
            "heightPoints",
            "widthPixels",
            "heightPixels",
            "topInsetPoints",
        )
    }
    signature = [
        source.stream.camera,
        mode,
        metadata.get("profile"),
        metadata.get("screenCornersMM"),
        metadata.get("position"),
        metadata.get("placement"),
        metadata.get("distanceMM"),
        geometry,
    ]
    key = hashlib.sha256(json.dumps(signature, sort_keys=True).encode()).hexdigest()
    return {
        "setup": key,
        "camera": source.stream.camera,
        "mode": mode.get("configuration"),
        "zoom": mode.get("zoom"),
        "calibrated": "profile" in metadata,
        "position": metadata.get("position"),
        "placement": metadata.get("placement"),
        "distance_mm": metadata.get("distanceMM"),
        "screen_measured": "screenCornersMM" in metadata,
    }


@dataclass
class Scan:
    source: Source
    visits: list[Visit]
    frames: int = 0
    gaps: int = 0
    changes: int = 0
    quality: Counter[str] = field(default_factory=Counter)

    def observe(self, frame: Frame, policy: Policy) -> None:
        self.frames += 1
        self.gaps += int(frame.index > 0 and frame.reset)
        mode = (self.source.metadata or {}).get("mode", {})
        if mode and (
            frame.labels["effects"] != mode["effects"]
            or frame.labels["pixelFormat"] != mode["pixelFormat"]
        ):
            self.changes += 1
        if observation := frame.labels.get("reliability"):
            self.inspect(observation)
        log = self.source.targets
        t = float(frame.time)
        if log and (index := log.active(t)) is not None:
            visit = self.visits[index]
            eligible = (
                log.times[2 * index] + policy.margin
                <= t
                < log.events[2 * index + 1]["hostSeconds"] - policy.margin
                if visit.outcome == "completed"
                else log.fixation_index(t, policy.settle, policy.margin) == index
            )
            visit.observe(t, eligible)
            if eligible and observation:
                visit.quality[observation.verdict] += 1

    def inspect(self, observation: Reliability) -> None:
        self.quality[observation.verdict] += 1
        self.quality["blink_" + observation.blink] += 1
        right = bool(observation.right and observation.right.iris_valid)
        left = bool(observation.left and observation.left.iris_valid)
        self.quality[
            "both_irises" if right and left else "one_iris" if right or left else "no_iris"
        ] += 1
        for reason in (*observation.faults, *observation.warnings):
            self.quality["issue_" + reason] += 1

    @property
    def exclusions(self) -> list[str]:
        meta = self.source.metadata or {}
        return [
            name
            for name, value in (
                ("no_camera_metadata", not meta),
                ("synthetic", meta.get("synthetic")),
                ("auxiliary", self.source.stream.split == "auxiliary_only"),
                ("drops", self.source.dropped),
                ("gaps", self.gaps or meta.get("gaps")),
                ("changes", self.changes or meta.get("changes")),
                ("no_targets", not self.source.targets),
                (
                    "unmatched_clock",
                    self.source.targets
                    and not self.source.targets.display["captureTimestampsOnHostClock"],
                ),
            )
            if value
        ]

    @property
    def name(self) -> str:
        log = self.source.targets
        return log.display["scenario"]["name"] if log and "scenario" in log.display else "unguided"

    @property
    def lighting(self) -> str:
        value = (self.source.metadata or {}).get("lighting", "unknown")
        if not isinstance(value, str):
            raise ValueError("invalid lighting")
        return value.strip().casefold() or "unknown"

    def summary(self) -> Record:
        stream = self.source.stream
        meta = self.source.metadata or {}
        return {
            **setup(self.source),
            "session": stream.session,
            "day": stream.day.isoformat(),
            "split": stream.split,
            "scenario": self.name,
            "lighting": self.lighting,
            "distance_mm": meta.get("distanceMM"),
            "frames": self.frames,
            "dropped": self.source.dropped,
            "gaps": self.gaps,
            "changed_frames": self.changes,
            "excluded": self.exclusions,
            "quality": dict(self.quality) or None,
            "planned": meta.get("plannedTargets"),
            "outcomes": dict(Counter(v.outcome for v in self.visits)),
            "eligible_fixation_frames": sum(
                v.eligible for v in self.visits if v.cell.task == "fixate"
            ),
            "credited_visits": 0
            if self.exclusions or self.name == "unguided"
            else sum(v.outcome in ("correct", "completed") for v in self.visits),
            "timed_seconds": sum(v.seconds for v in self.visits if v.outcome == "completed"),
        }


def scan(source: Source, policy: Policy) -> Scan:
    result = Scan(source, _visits(source))
    frames = source.read()
    if (
        policy.host
        and source.stream.split in ("train", "validation", "evaluator")
        and source.metadata
        and not source.metadata["synthetic"]
    ):
        frames = with_reliability(frames, detector_rows(source, policy.host, "--check-reliability"))
    for frame in frames:
        result.observe(frame, policy)
    for index, visit in enumerate(result.visits):
        if visit.outcome in ("correct", "completed") and visit.eligible < policy.min_frames:
            visit.outcome = "too_short"
        if visit.outcome == "completed" and source.targets:
            onset = source.targets.times[2 * index]
            stop = source.targets.events[2 * index + 1]["hostSeconds"]
            if (
                visit.first_active is None
                or visit.last_active is None
                or visit.first_active - onset > 0.1
                or stop - visit.last_active > 0.1
            ):
                visit.outcome = "truncated"
    return result
