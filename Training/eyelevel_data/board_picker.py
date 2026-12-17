"""Select the four extreme inner corners on one local luma frame."""

import os
import sys
import tkinter as tk
from collections.abc import Callable
from math import ceil
from pathlib import Path

import numpy as np

from .core import Array


def window() -> tk.Tk:
    # The uv interpreter can have Tcl scripts in the base installation, outside the venv.
    for name, version in (("tcl", tk.TclVersion), ("tk", tk.TkVersion)):
        path = Path(sys.base_prefix) / "lib" / f"{name}{version}"
        if path.is_dir():
            os.environ.setdefault(f"{name.upper()}_LIBRARY", str(path))
    try:
        return tk.Tk()
    except tk.TclError as exc:
        raise ValueError("cannot open board picker. Supply corners for each frame") from exc


def pick(image: Array, index: int, detect: Callable[[Array], Array]) -> list[list[float]]:
    root = window()
    try:
        return Picker(root, image, index, detect).run()
    finally:
        root.destroy()


class Picker:
    def __init__(
        self, root: tk.Tk, image: Array, index: int, detect: Callable[[Array], Array]
    ) -> None:
        self.root = root
        self.detect = detect
        self.points: list[list[float]] = []
        self.ready = False
        self.accepted = False
        self.root.title(f"Board calibration · Frame {index}")
        self.status = tk.Label(root, pady=9)
        self.status.pack()
        h, w = image.shape
        self.scale = max(
            1,
            ceil(w / max(1, root.winfo_screenwidth() - 60)),
            ceil(h / max(1, root.winfo_screenheight() - 160)),
        )
        view = image[:: self.scale, :: self.scale]
        if view.dtype != np.uint8:
            view = (view >> 8).astype(np.uint8)
        h, w = view.shape
        raw = f"P5\n{w} {h}\n255\n".encode() + view.tobytes()
        self.photo = tk.PhotoImage(master=root, data=raw, format="PPM")
        self.canvas = tk.Canvas(root, width=w, height=h, highlightthickness=0)
        self.canvas.pack()
        self.canvas.create_image(0, 0, image=self.photo, anchor="nw")
        self.canvas.bind("<Button-1>", lambda event: self.add(event.x, event.y))
        root.bind("<Return>", lambda _: self.accept())
        root.bind("<Escape>", lambda _: root.quit())
        root.protocol("WM_DELETE_WINDOW", root.quit)
        actions = tk.Frame(root, pady=8)
        actions.pack()
        for name, command in (
            ("Cancel", root.quit),
            ("Reset", self.reset),
            ("Accept", self.accept),
        ):
            tk.Button(actions, text=name, command=command).pack(side="left")
        self.reset()

    def reset(self) -> None:
        self.points.clear()
        self.ready = False
        self.canvas.delete("mark")
        self.status.configure(text="Inner corners clockwise from top left")

    def add(self, x: int, y: int) -> None:
        if len(self.points) == 4:
            return
        self.points.append([x * self.scale + 0.5, y * self.scale + 0.5])
        self.mark(x, y, "orange")
        if len(self.points) == 4:
            try:
                refined = self.detect(np.asarray(self.points))
            except (ValueError, np.linalg.LinAlgError) as exc:
                self.status.configure(text=f"{exc}. Select Reset.")
                return
            for a, b in (refined - 0.5) / self.scale:
                self.mark(a, b, "cyan")
            self.ready = True
            self.status.configure(text="Check all cyan marks before you accept.")

    def mark(self, x: float, y: float, color: str) -> None:
        self.canvas.create_oval(x - 4, y - 4, x + 4, y + 4, outline=color, width=2, tags="mark")

    def accept(self) -> None:
        if self.ready:
            self.accepted = True
            self.root.quit()

    def run(self) -> list[list[float]]:
        self.root.mainloop()
        if not self.accepted:
            raise ValueError("cancelled board selection")
        return self.points
