"""Decode unpadded recorder planes. Keep ten-bit samples in their original high bits."""

import ctypes
import hashlib
from functools import cache
from typing import BinaryIO

import numpy as np

from .core import Array
from .files import Record, integer

_FORMATS = {
    int.from_bytes(name, "big"): width
    for name, width in [(b"420v", 1), (b"420f", 1), (b"x420", 2), (b"xf20", 2)]
}


def validate(frame: Record, offset: int, size: int) -> int:
    sample = _FORMATS.get(integer(frame["pixelFormat"]))
    planes = frame["planes"]
    if not sample or len(planes) != 2:
        raise ValueError("unsupported pixel format or plane count")
    w, h = integer(planes[0]["width"]), integer(planes[0]["height"])
    if not (1 <= w <= 8192 and 1 <= h <= 8192):
        raise ValueError("invalid dimensions")
    for i, plane in enumerate(planes):
        width, height = ((w + 1) // 2, (h + 1) // 2) if i else (w, h)
        row = width * sample * (i + 1)
        expected = {
            "width": width,
            "height": height,
            "bytesPerRow": row,
            "rawLength": row * height,
            "offset": offset,
        }
        if any(integer(plane[k]) != v for k, v in expected.items()):
            raise ValueError("invalid plane layout")
        length = integer(plane["storedLength"])
        if not 1 <= length <= min(size - offset, row * height):
            raise ValueError("invalid stored length")
        offset += length
    return offset


@cache
def _decoder():
    routine = ctypes.CDLL("/usr/lib/libcompression.dylib").compression_decode_buffer
    routine.argtypes = [
        ctypes.c_void_p,
        ctypes.c_size_t,
        ctypes.c_char_p,
        ctypes.c_size_t,
        ctypes.c_void_p,
        ctypes.c_int,
    ]
    routine.restype = ctypes.c_size_t
    return routine


def _read(src: BinaryIO, plane: Record) -> bytes:
    stored = src.read(plane["storedLength"])
    if len(stored) != plane["storedLength"]:
        raise ValueError("short plane")
    size = plane["rawLength"]
    if len(stored) == size:
        return stored
    dst = ctypes.create_string_buffer(size + 1)
    if _decoder()(dst, size + 1, stored, len(stored), None, 0x801) != size:
        raise ValueError("invalid LZFSE plane")
    return dst.raw[:size]


def decode(src: BinaryIO, frame: Record) -> tuple[Array, ...]:
    digest = hashlib.sha256()
    result = []
    dtype = "u1" if _FORMATS[frame["pixelFormat"]] == 1 else "<u2"
    for i, plane in enumerate(frame["planes"]):
        data = _read(src, plane)
        digest.update(data)
        shape = (plane["height"], plane["width"])
        result.append(np.frombuffer(data, dtype=dtype).reshape((*shape, 2) if i else shape))
    if digest.hexdigest() != frame["sha256"]:
        raise ValueError(f"frame {frame['index']} checksum mismatch")
    return tuple(result)
