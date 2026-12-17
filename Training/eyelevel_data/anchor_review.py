"""Collect independent eye landmarks on unmarked source frames."""

from __future__ import annotations

import hashlib
import json
import os
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path
from typing import TYPE_CHECKING, TextIO

import numpy as np

from .core import Array, Frame
from .files import Record, child, integer, local, number, records

if TYPE_CHECKING:
    import tkinter as tk

SIDES = ("right", "left")


def identity(frame: Frame) -> Record:
    return {
        "session": frame.stream.session,
        "camera": frame.stream.camera,
        "index": frame.index,
        "pts": frame.time.numerator,
        "scale": frame.time.denominator,
        "sha256": frame.labels["sha256"],
    }


def _bounds(points: list[list[float]], shape: tuple[int, ...]) -> None:
    height, width = shape
    for x, y in points:
        if not 0 <= number(x) < width or not 0 <= number(y) < height:
            raise ValueError("reference outside frame")


def validate(eyes: Record, shape: tuple[int, ...]) -> None:
    if set(eyes) != set(SIDES):
        raise ValueError("expected both eyes")
    previous = -1
    for side in SIDES:
        eye = eyes[side]
        if eye["state"] in ("occluded", "uncertain"):
            if len(eye) != 1:
                raise ValueError("unexpected hidden landmarks")
            continue
        if eye["state"] not in ("open", "closed"):
            raise ValueError("invalid reference state")
        points = eye["points"]
        if len(points) != (3 if eye["state"] == "open" else 2):
            raise ValueError("missing reference landmarks")
        _bounds(points, shape)
        if not previous < points[0][0] < points[1][0]:
            raise ValueError("mark corners from left to right")
        previous = points[1][0]
        if len(points) == 3 and not points[0][0] <= points[2][0] <= previous:
            raise ValueError("iris outside eye")


class Picker:
    def __init__(self, root: tk.Tk) -> None:
        import tkinter as tk

        self.root = root
        self.status = tk.Label(root, pady=8)
        self.status.pack()
        self.canvas = tk.Canvas(root, highlightthickness=0)
        self.canvas.pack()
        self.canvas.bind("<Button-1>", lambda e: self.click(e.x, e.y))
        actions = tk.Frame(root, pady=8)
        actions.pack()
        for name in ("Open", "Closed", "Occluded", "Uncertain", "Reset", "Cancel"):
            tk.Button(actions, text=name, command=lambda n=name: self.action(n.lower())).pack(
                side="left"
            )
        root.bind("<Escape>", lambda _: root.quit())
        root.protocol("WM_DELETE_WINDOW", root.quit)

    def show(self, image: Array, scale: int = 1) -> None:
        import tkinter as tk

        h, w = image.shape
        raw = f"P5\n{w} {h}\n255\n".encode() + image.tobytes()
        self.photo = tk.PhotoImage(master=self.root, data=raw, format="PPM").zoom(scale)
        self.canvas.delete("all")
        self.canvas.configure(width=w * scale, height=h * scale)
        self.canvas.create_image(0, 0, image=self.photo, anchor="nw")

    def reset(self) -> None:
        self.points: list[list[float]] = []
        self.zoomed = False
        self.show(self.image[:: self.step, :: self.step])
        self.status.configure(
            text=f"Click the person's {self.side} eye, or select Occluded or Uncertain."
        )

    def click(self, x: int, y: int) -> None:
        if not self.zoomed:
            self.x = max(0, x * self.step - 80)
            self.y = max(0, y * self.step - 48)
            self.show(self.image[self.y : self.y + 96, self.x : self.x + 160], 4)
            self.zoomed = True
            self.status.configure(
                text="Mark corners left to right. For an open eye, add the iris center."
            )
        elif len(self.points) < 3:
            self.points.append([self.x + (x + 0.5) / 4, self.y + (y + 0.5) / 4])
            self.canvas.create_oval(x - 4, y - 4, x + 4, y + 4, outline="cyan", width=2)

    def action(self, state: str) -> None:
        if state == "reset":
            self.reset()
            return
        if state in ("open", "closed") and len(self.points) != (3 if state == "open" else 2):
            self.status.configure(text="Check the number of points. Select Reset to start again.")
            return
        if state != "cancel":
            self.result = {"state": state}
            if state in ("open", "closed"):
                self.result["points"] = self.points
        self.root.quit()

    def review(self, frame: Frame) -> Record:
        self.root.title(f"Independent eye review · Frame {frame.index}")
        plane = frame.planes[0]
        self.image = plane if plane.dtype == np.uint8 else (plane >> 8).astype(np.uint8)
        h, w = plane.shape
        self.step = max(
            1,
            int(
                np.ceil(
                    max(
                        w / max(1, self.root.winfo_screenwidth() - 80),
                        h / max(1, self.root.winfo_screenheight() - 180),
                    )
                )
            ),
        )
        eyes: Record = {side: {"state": "uncertain"} for side in SIDES}
        for side in SIDES:
            self.side = side
            self.reset()
            while True:
                self.result: Record = {}
                self.root.mainloop()
                if not self.result:
                    raise ValueError("review cancelled")
                eyes[side] = self.result
                try:
                    validate(eyes, plane.shape)
                except ValueError as exc:
                    self.reset()
                    self.status.configure(text=f"{exc}. Click the {side} eye again.")
                else:
                    break
        return eyes


def path(catalog: Path) -> Path:
    return child(local(catalog).parent, "eye-references.jsonl")


@contextmanager
def _picker():
    from .board_picker import window

    root = window()
    try:
        yield Picker(root)
    finally:
        root.destroy()


def _write(file: TextIO, frames: Iterator[Frame], stride: int, picker: Picker) -> None:
    digest = hashlib.sha256()

    def append(line: Record) -> None:
        raw = json.dumps(line) + "\n"
        digest.update(raw.encode())
        file.write(raw)

    count = 0
    append({"stride": stride})
    for frame in frames:
        count += 1
        if frame.index % stride == 0:
            append({"reference": {**identity(frame), "eyes": picker.review(frame)}})
    file.write(json.dumps({"end": {"frames": count, "sha256": digest.hexdigest()}}) + "\n")
    file.flush()


def label(catalog: Path, frames: Iterator[Frame], stride: int) -> Path:
    if stride < 1:
        raise ValueError("invalid sampling stride")
    output = path(catalog)
    file = output.open("x")
    try:
        with file, _picker() as picker:
            os.fchmod(file.fileno(), 0o600)
            _write(file, frames, stride, picker)
    except BaseException:
        output.unlink()
        raise
    return output


def reviewed(catalog: Path, frames: Iterator[Frame]) -> Iterator[tuple[Frame, Record | None]]:
    rows = records(path(catalog), 4096)
    first = next(rows, None)
    if not first or first[1] != "stride" or integer(first[2]) < 1:
        raise ValueError("missing review stride")
    digest = hashlib.sha256(first[0])
    count = 0
    for frame in frames:
        count += 1
        eyes = None
        if frame.index % first[2] == 0:
            line = next(rows, None)
            if not line or line[1] != "reference":
                raise ValueError("missing scheduled reference")
            digest.update(line[0])
            row = line[2]
            eyes = row.pop("eyes")
            for key in ("pts", "scale", "index"):
                integer(row[key])
            if row != identity(frame):
                raise ValueError("reference frame mismatch")
            validate(eyes, frame.planes[0].shape)
        yield frame, eyes
    end = next(rows, None)
    if (
        not end
        or end[1] != "end"
        or end[2] != {"frames": count, "sha256": digest.hexdigest()}
        or next(rows, None)
    ):
        raise ValueError("invalid reference count")
