"""Compare verified visits with a collection plan fixed before detector analysis."""

from collections import Counter, defaultdict
from dataclasses import asdict, dataclass, field
from datetime import date
from math import ceil

from .coverage_scan import Cell, Scan, Visit, setup
from .files import Record
from .scenario import SPLITS, expected_steps

STARTER = (
    "train:grid",
    "train:head",
    "train:eyelids",
    "train:camera:10:2",
    "train:occlusions",
    "validation:grid",
    "validation:head",
    "evaluator:fine:2:2",
    "test:grid",
    "test:head",
    "test:occlusions",
    "test:free",
)


@dataclass(frozen=True)
class Goal:
    split: str
    scenario: str
    visits: int = 1
    days: int = 1

    @classmethod
    def parse(cls, text: str):
        parts = text.split(":")
        if not 2 <= len(parts) <= 4 or parts[0] not in SPLITS.get(parts[1], ()):
            raise ValueError("expected SPLIT:SCENARIO[:VISITS[:DAYS]]")
        goal = cls(parts[0], parts[1], *map(int, parts[2:]))
        if not 1 <= goal.days <= goal.visits:
            raise ValueError("require 1 <= days <= visits")
        return goal

    def steps(self, seed: int = 1) -> list[Record]:
        return list(expected_steps({"name": self.scenario, "seed": seed, "rounds": 1}))


@dataclass
class Totals:
    quality: Counter[str] = field(default_factory=Counter)
    visits: int = 0
    frames: int = 0
    seconds: float = 0
    days: set[str] = field(default_factory=set)
    sessions: set[str] = field(default_factory=set)

    def add(self, scan: Scan, visit: Visit) -> None:
        self.quality.update(visit.quality)
        self.visits += 1
        self.frames += visit.eligible
        self.seconds += visit.seconds
        self.days.add(scan.source.stream.day.isoformat())
        self.sessions.add(scan.source.stream.session)

    def summary(self, cell: Cell, goal: Goal) -> Record:
        return {
            **asdict(cell),
            "visits": self.visits,
            "frames": self.frames,
            "seconds": round(self.seconds, 4),
            "quality": dict(self.quality) or None,
            "days": sorted(self.days),
            "sessions": len(self.sessions),
            "missing_visits": max(0, goal.visits - self.visits),
            "missing_days": max(0, goal.days - len(self.days)),
        }


def matrix(
    scans: list[Scan], goal: Goal, light: str | None, *, selection: list[Record] | None = None
) -> Record:
    quotas = (
        Counter(Cell.from_step(step) for step in selection)
        if selection
        else {Cell.from_step(step): goal.visits for step in goal.steps()}
    )
    totals = {cell: Totals() for cell in quotas}
    for scan in scans:
        if scan.source.stream.split != goal.split or scan.name != goal.scenario or scan.exclusions:
            continue
        if light and scan.lighting != light:
            continue
        for visit in scan.visits:
            if visit.outcome in ("correct", "completed"):
                totals[visit.cell].add(scan, visit)
    cells = [
        {
            **v.summary(k, Goal(goal.split, goal.scenario, quotas[k], goal.days)),
            "required_visits": quotas[k],
        }
        for k, v in totals.items()
    ]
    missing = sum(bool(c["missing_days"] or c["missing_visits"]) for c in cells)
    return {
        **asdict(goal),
        "visits": next(iter(quotas.values())) if len(set(quotas.values())) == 1 else None,
        "lighting": light,
        "cells": cells,
        "missing_cells": missing,
        "covered_cells": len(cells) - missing,
    }


def prioritize(goal: Goal, missing: list[Record]) -> int:
    # An early stop should still cover as many missing positions as possible.
    if goal.scenario not in ("grid", "pilot", "head", "fine"):
        return 1
    wanted = {Cell(c["task"], c["pose"], c["target"]) for c in missing}

    def cost(seed: int) -> int:
        return sum(i for i, s in enumerate(goal.steps(seed)) if Cell.from_step(s) in wanted)

    return min(range(1, 33), key=cost)


def useful_rounds(cell: Record, day: str | None) -> int:
    # Leave one visit for each distinct day that must come after this recording.
    new_day = cell["missing_days"] > 0 and day not in cell["days"]
    reserve = cell["missing_days"] - int(new_day)
    return max(int(new_day), cell["missing_visits"] - reserve)


def suggestion(group: Record, today: str, occupied: str | None) -> Record:
    missing = [c for c in group["cells"] if c["missing_visits"] or c["missing_days"]]
    useful = [c for c in missing if useful_rounds(c, today)]
    available = occupied in (None, group["split"]) and bool(useful)
    requested = useful if available else missing
    goal = Goal(group["split"], group["scenario"])
    rounds = min(10, max(useful_rounds(c, today if available else None) for c in requested))
    # Include time for the full answer window, transitions and manual breaks.
    seconds = ceil(
        rounds * sum((s["seconds"] or 5) + 0.7 + 5 * (s["seconds"] > 0) for s in goal.steps()) + 30
    )
    return {
        "split": goal.split,
        "scenario": goal.scenario,
        "lighting": group["lighting"],
        "rounds": rounds,
        "seed": prioritize(goal, requested),
        "suggested_seconds": seconds,
        "missing_cells": len(missing),
        "can_record_today": available,
    }


def plan(scans: list[Scan], goals: list[Goal], lights: list[str], cameras: list[str]) -> Record:
    today = date.today().isoformat()
    occupied = next(
        (s.source.stream.split for s in scans if s.source.stream.day.isoformat() == today), None
    )
    groups: dict[str, list[Scan]] = defaultdict(list)
    for scan in scans:
        if scan.source.metadata and not scan.source.metadata["synthetic"] and scan.source.targets:
            groups[setup(scan.source)["setup"]].append(scan)
    setups = {key: setup(values[0].source) for key, values in groups.items()}
    known = {s["camera"] for s in setups.values()}
    for camera in sorted(set(cameras) - known):
        setups[camera] = {"setup": None, "camera": camera}
    if not setups:
        setups["new"] = {"setup": None, "camera": None}
    results = []
    actions = []
    for key, device in sorted(setups.items()):
        rows = [matrix(groups[key], goal, light) for goal in goals for light in (lights or [None])]
        results.append({**device, "groups": rows})
        actions.extend(
            {**device, **suggestion(row, today, occupied)} for row in rows if row["missing_cells"]
        )
    actions.sort(key=lambda a: not a["can_record_today"])
    covered = sum(row["covered_cells"] for device in results for row in device["groups"])
    total = covered + sum(a["missing_cells"] for a in actions)
    return {
        "required_cells": total,
        "covered_cells": covered,
        "coverage": covered / total,
        "complete": not actions,
        "day": today,
        "today_split": occupied,
        "next": actions[0] if actions else None,
        "actions": actions,
        "setups": results,
    }
