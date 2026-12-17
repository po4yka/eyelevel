"""Causal, bounded iteration over one ordered stream at a time."""

from collections import deque
from collections.abc import Callable, Iterable, Iterator, Mapping
from dataclasses import dataclass, field
from datetime import date
from fractions import Fraction
from hashlib import sha256
from itertools import batched
from pathlib import Path
from typing import Any

import numpy as np

from .targets import Targets

type Array = np.ndarray[Any, Any]


@dataclass(frozen=True, slots=True)
class Stream:
    session: str
    camera: str
    day: date
    split: str
    intent: str


@dataclass(frozen=True, slots=True)
class Frame:
    stream: Stream
    index: int
    time: Fraction
    delta: Fraction | None
    reset: bool
    planes: tuple[Array, ...] = field(repr=False)
    labels: Mapping[str, Any] = field(repr=False)
    drops: tuple[tuple[Fraction, str], ...] = ()
    track_reset: bool = False

    @property
    def starts_window(self) -> bool:
        return self.reset or self.track_reset


class Cadence:
    """Use only intervals that precede the current frame, as in PlayerTimeline."""

    def __init__(self) -> None:
        self.history: deque[float] = deque(maxlen=15)

    def gap(self, delta: Fraction | None, declared: bool) -> bool:
        prior = sorted(self.history)
        limit = min(0.1, 1.6 * prior[len(prior) // 2]) if prior else 0.1
        if declared or delta is None or delta <= 0 or float(delta) > limit + 1e-9:
            self.history.clear()
            return True
        self.history.append(float(delta))
        return False


@dataclass(frozen=True, slots=True)
class Window:
    frames: tuple[Frame, ...]

    @property
    def anchor(self) -> Frame:
        return self.frames[-1]

    def pixels(self, plane: int = 0) -> Array:
        """Stack time first. No interpolation, padding or range conversion."""
        return np.stack([frame.planes[plane] for frame in self.frames])

    def rng(self, seed: int, epoch: int = 0) -> np.random.Generator:
        """Use one reproducible transform per window, independent of worker order."""
        item = self.anchor
        key = (seed, epoch, item.stream.session, item.stream.camera, item.index, len(self.frames))
        return np.random.default_rng(int.from_bytes(sha256(repr(key).encode()).digest()[:16]))


def windows(frames: Iterable[Frame], length: int, stride: int = 1) -> Iterator[Window]:
    """Yield complete windows. Restart stride and history at each discontinuity."""
    if length < 1 or stride < 1:
        raise ValueError("length and stride must be positive")
    history: deque[Frame] = deque(maxlen=length)
    count = 0
    for frame in frames:
        if frame.starts_window or not history or history[-1].stream != frame.stream:
            history.clear()
            count = 0
        elif frame.index != history[-1].index + 1 or frame.time <= history[-1].time:
            raise ValueError("nonconsecutive frames without reset")
        history.append(frame)
        count += 1
        if count >= length and (count - length) % stride == 0:
            yield Window(tuple(history))


@dataclass(frozen=True)
class Source:
    stream: Stream
    read: Callable[[], Iterator[Frame]] = field(repr=False)
    targets: Targets | None = field(default=None, repr=False)
    directory: Path | None = field(default=None, repr=False)
    dropped: int = 0
    metadata: dict[str, Any] | None = field(default=None, repr=False)


class Dataset:
    def __init__(self, sources: Iterable[Source]):
        self.sources = tuple(sources)
        if not self.sources:
            raise ValueError("empty dataset")
        sessions = {}
        days = {}
        seen = set()
        for source in self.sources:
            s = source.stream
            if (s.session, s.camera) in seen:
                raise ValueError("duplicate stream")
            seen.add((s.session, s.camera))
            if sessions.setdefault(s.session, (s.day, s.split)) != (s.day, s.split):
                raise ValueError("conflicting session assignments")
            if days.setdefault(s.day, s.split) != s.split:
                raise ValueError("day shared between splits")

    def frames(
        self,
        split: str,
        *,
        day: date | None = None,
        session: str | None = None,
        camera: str | None = None,
    ) -> Iterator[Frame]:
        found = False
        for source in self.sources:
            s = source.stream
            if s.split != split or (day is not None and s.day != day):
                continue
            if session is not None and s.session != session:
                continue
            if camera is not None and s.camera != camera:
                continue
            found = True
            yield from source.read()
        if not found:
            raise ValueError("no matching stream in this split")


def batches[T](
    samples: Iterable[Window], size: int, transform: Callable[[Window], T]
) -> Iterator[tuple[T, ...]]:
    """Keep a short final batch. Transform each complete window exactly once."""
    yield from batched(map(transform, samples), size, strict=False)
