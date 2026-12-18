"""Collect measured events independently of target responses and fixation eligibility."""

from fractions import Fraction

from .files import Record, integer, number


class Events:
    def __init__(self) -> None:
        self.start: Fraction | None = None
        self.duration = 0.0
        self.frames = 0
        self.paired = 0
        self.items: list[Record] = []
        self.trace: list[Record] = []

    def timestamp(self, index: int, time: Fraction) -> float:
        if self.start is None:
            self.start = time
        elapsed = float(time - self.start)
        if index != self.frames or (index and elapsed <= self.duration):
            raise ValueError("out-of-order event input")
        self.frames += 1
        self.duration = elapsed
        return elapsed

    def sample(self, packet: Record, activity: Record) -> None:
        right, left = packet["right"], packet["left"]
        self.observe(activity, right is not None and left is not None)
        self.trace.append(
            {
                "time": packet["time"],
                "reset": packet["reset"],
                "right": right["point"] if right else None,
                "left": left["point"] if left else None,
            }
        )

    def observe(self, activity: Record, paired: bool) -> None:
        phase = activity["phase"]
        self.paired += int(paired)
        if not paired and phase != "unavailable":
            raise ValueError("eye movement without a binocular measurement")
        if phase in ("unavailable", "moving", "acquiring") and "event" not in activity:
            return
        if phase not in ("fixation", "saccade"):
            raise ValueError("invalid gaze activity")
        event = activity["event"]
        first, last = integer(event["first"]), integer(event["last"])
        start, end = number(event["start"]), number(event["end"])
        if (
            event["kind"] != phase
            or not 0 <= first < last < self.frames
            or not 0 <= start < end <= self.duration
            or last != self.frames - (1 if phase == "fixation" else 2)
        ):
            raise ValueError("gaze event does not match the frame")
        if self.items:
            previous = self.items[-1]
            if phase == "fixation" and previous["kind"] == phase and first == previous["first"]:
                if start != previous["start"] or last != previous["last"] + 1:
                    raise ValueError("discontinuous fixation")
                self.items[-1] = event
                return
            if first < previous["last"] or start < previous["end"]:
                raise ValueError("overlapping gaze events")
        self.items.append(event)

    def report(self) -> Record:
        return {
            "frames": self.frames,
            "paired": self.paired,
            "duration": self.duration,
            "items": self.items,
            "trace": self.trace,
        }
