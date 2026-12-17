"""Validate the versioned recorder plan independently of the event stream."""

from collections.abc import Iterator
from dataclasses import dataclass

from .files import Record, integer, number

GRID = [
    0.5 + 0.45 * sign * abs(pos) ** 1.5
    for sign, pos in ((-1, 1), (-1, 0.5), (1, 0), (1, 0.5), (1, 1))
]
_SMALL = [0.05, 0.5, 0.95]
_POSES = ("level", "left", "right", "down", "up")
_SPLITS = ("train", "validation", "test", "evaluator")
SPLITS = {
    "pilot": _SPLITS,
    "grid": _SPLITS,
    "head": _SPLITS,
    "fine": ("evaluator",),
    "camera": ("train",),
    "eyelids": ("train",),
    "occlusions": _SPLITS[:3],
    "free": ("test",),
}


@dataclass
class _Shuffle:
    state: int

    def draw(self, upper: int) -> int:
        mask = 2**64 - 1
        self.state = (self.state + 0x9E3779B97F4A7C15) & mask
        z = self.state
        z = ((z ^ (z >> 30)) * 0xBF58476D1CE4E5B9) & mask
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & mask
        return (z ^ (z >> 31)) % upper

    def grid(self, xs: list[float], ys: list[float]) -> Iterator[tuple[float, float, str]]:
        points = [(x, y) for y in ys for x in xs]
        for i in reversed(range(len(points))):
            j = self.draw(i + 1)
            points[i], points[j] = points[j], points[i]
        for x, y in points:
            yield x, y, ("up", "down", "left", "right")[self.draw(4)]


def _blocks(name: str, rng: _Shuffle):
    if name in ("pilot", "grid", "head"):
        axis = GRID if name == "grid" else _SMALL
        for pose in _POSES if name == "head" else ("level",):
            yield "fixate", pose, 0, rng.grid(axis, axis)
    elif name == "fine":
        for y in (0.08, 0.5):
            yield "fixate", "level", 0, rng.grid([0.47, 0.5, 0.53], [y - 0.03, y, y + 0.03])
    elif name == "eyelids":
        for pose in ("level", "down", "up"):
            for y in GRID:
                for task in ("open", "blink", "squint"):
                    yield task, pose, 3, [(0.5, y, "up")]
    else:
        for task, pose, duration in _neutral(name):
            yield task, pose, duration, [(0.5, 0.5, "up")]


def _neutral(name: str):
    if name == "camera":
        for pose in (*_POSES, "natural"):
            yield "camera", pose, 20
            yield "speak", pose, 10
    elif name == "occlusions":
        yield "hand", "natural", 8
        yield "cup", "natural", 8
        yield "microphone", "natural", 8
        yield "hair", "natural", 8
    else:
        yield "free", "natural", 60


def expected_steps(plan: Record) -> Iterator[Record]:
    rng = _Shuffle(plan["seed"])
    block = index = 0
    for _ in range(plan["rounds"]):
        for task, pose, seconds, points in _blocks(plan["name"], rng):
            block += 1
            for x, y, orientation in points:
                target = {"index": index, "x": x, "y": y, "orientation": orientation}
                yield {
                    "block": block,
                    "task": task,
                    "pose": pose,
                    "seconds": seconds,
                    "target": target,
                }
                index += 1


def selected_steps(plan: Record) -> Iterator[Record]:
    if plan["version"] == 1:
        if "sourceSteps" in plan:
            raise ValueError("unexpected scenario selection")
        yield from expected_steps(plan)
        return
    indices = plan.get("sourceSteps")
    full = list(expected_steps(plan))
    if not isinstance(indices, list) or not 0 < len(indices) <= len(full):
        raise ValueError("invalid scenario selection")
    block = previous_block = 0
    previous = -1
    for local, index in enumerate(indices):
        if not previous < integer(index) < len(full):
            raise ValueError("invalid scenario index")
        step = full[index]
        block += int(step["block"] != previous_block)
        previous, previous_block = index, step["block"]
        step["block"] = block
        step["target"]["index"] = local
        yield step


def validate(plan: Record) -> None:
    if (
        not isinstance(plan, dict)
        or integer(plan["version"]) not in (1, 2)
        or plan["split"] not in SPLITS.get(plan["name"], ())
        or not 0 <= integer(plan["seed"]) < 2**32
        or not 1 <= integer(plan["rounds"]) <= 10
        or not isinstance(plan["steps"], list)
    ):
        raise ValueError("invalid scenario")
    for step, expected in zip(plan["steps"], selected_steps(plan), strict=True):
        target = step["target"]
        integer(step["block"])
        integer(step["seconds"])
        integer(target["index"])
        for key in ("x", "y"):
            if abs(number(target[key]) - expected["target"][key]) > 1e-12:
                raise ValueError("invalid scenario position")
            expected["target"][key] = target[key]
        if step != expected:
            raise ValueError("scenario does not match seed or task")
