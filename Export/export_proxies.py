"""Exports the proxy graphs to Core ML. Reports their size, operators, compute devices, and parity.

Run from Export/: uv run python export_proxies.py. Git ignores the output directory, models/proxy/.
"""

import ctypes
import hashlib
import json
import os
import shutil
import tempfile
from collections import Counter
from collections.abc import Iterator
from contextlib import contextmanager
from pathlib import Path

import coremltools as ct
import numpy as np
import torch
from coremltools.models.compute_plan import MLComputePlan
from coremltools.proto import FeatureTypes_pb2

from proxy_graphs import ProxyDispatch, ProxyEstimator, ProxyGenerator, generator_inputs

OUTPUT = Path(__file__).resolve().parent.parent / "models" / "proxy"
GENERATOR_IO = (("source_rgb", "input_mask", "control", "state_in"), ("generated_rgb", "state_out"))
GRAPHS: dict[str, tuple[type[torch.nn.Module], tuple[str, ...], tuple[str, ...]]] = {
    "proxy_generator": (ProxyGenerator, *GENERATOR_IO),
    "proxy_estimator": (ProxyEstimator, ("source_rgb",), ("values", "occlusion_mask")),
    "proxy_dispatch": (ProxyDispatch, *GENERATOR_IO),
}
UNITS = (
    ct.ComputeUnit.CPU_ONLY,
    ct.ComputeUnit.CPU_AND_GPU,
    ct.ComputeUnit.CPU_AND_NE,
    ct.ComputeUnit.ALL,
)


def size(model: torch.nn.Module, inputs: tuple[torch.Tensor, ...]) -> tuple[int, int]:
    """Parameters, and multiply-accumulate operations of the weight layers for one call."""
    macs = 0

    def count(layer: torch.nn.Conv2d | torch.nn.Linear, _: object, output: torch.Tensor) -> None:
        nonlocal macs
        macs += output.numel() * layer.weight[0].numel()

    layers = [m for m in model.modules() if isinstance(m, torch.nn.Conv2d | torch.nn.Linear)]
    hooks = [layer.register_forward_hook(count) for layer in layers]
    with torch.no_grad():
        model(*inputs)
    for hook in hooks:
        hook.remove()
    return sum(p.numel() for p in model.parameters()), macs


def convert(
    model: torch.nn.Module, inputs: tuple[torch.Tensor, ...], names: tuple, path: Path
) -> None:
    traced = torch.jit.trace(model, inputs)
    half = np.float16
    package = ct.convert(
        traced,
        inputs=[
            ct.TensorType(n, shape=t.shape, dtype=half)
            for n, t in zip(names[0], inputs, strict=True)
        ],
        outputs=[ct.TensorType(n, dtype=half) for n in names[1]],
        convert_to="mlprogram",
        compute_precision=ct.precision.FLOAT16,
        minimum_deployment_target=ct.target.macOS15,
    )
    assert isinstance(package, ct.models.MLModel)
    package.save(str(path))


def devices(compiled: str, unit: ct.ComputeUnit) -> Counter[str]:
    """The compute device that Core ML prefers for each operation of the compiled graph."""
    plan = MLComputePlan.load_from_path(compiled, compute_units=unit)
    program = plan.model_structure.program
    assert program is not None
    usage: Counter[str] = Counter()
    for operation in program.functions["main"].block.operations:
        device = plan.get_compute_device_usage_for_mlprogram_operation(operation)
        if device is not None:
            name = type(device.preferred_compute_device).__name__
            name = name.removeprefix("ML").removesuffix("ComputeDevice")
            usage[f"{operation.operator_name} on {name}"] += 1
    return usage


def array_type(name: str) -> int:
    """Resolve a dynamically generated protobuf enum by name."""
    message = FeatureTypes_pb2.DESCRIPTOR.message_types_by_name["ArrayFeatureType"]
    return message.enum_types_by_name["ArrayDataType"].values_by_name[name].number


def check_types(types: dict[str, int], names: tuple[str, ...]) -> None:
    """The package declares the tensor type. Python can return FP16 values as FP32."""
    if types != dict.fromkeys(names, array_type("FLOAT16")):
        raise ValueError(f"Expected FP16 outputs {names}, got {types}")


def difference(output: np.ndarray, reference: np.ndarray) -> float:
    """Reject a wrong output layout and non-finite values before comparison."""
    if output.shape != reference.shape or output.dtype not in (np.float16, np.float32):
        raise ValueError(f"Unexpected output shape or type: {output.shape}, {output.dtype}")
    delta = float(np.abs(output.astype(np.float32) - reference).max())
    if not np.isfinite(delta):
        raise ValueError("Non-finite output difference")
    return delta


def check_state(result: np.ndarray, again: np.ndarray, other: np.ndarray) -> None:
    """Require a response larger than twice the noise of two identical calls."""
    if difference(other, result) <= 2 * difference(again, result):
        raise ValueError("The output does not depend on state_in above device noise")


def report(name: str, path: Path, model: torch.nn.Module, inputs: tuple[torch.Tensor, ...]) -> None:
    _, input_names, output_names = GRAPHS[name]
    with torch.no_grad():
        expected = dict(zip(output_names, (t.numpy() for t in model(*inputs)), strict=True))
    feed = {n: t.numpy().astype(np.float16) for n, t in zip(input_names, inputs, strict=True)}
    for unit in UNITS:
        compiled = ct.models.MLModel(str(path), compute_units=unit)
        outputs = compiled.get_spec().description.output
        check_types(
            {item.name: item.type.multiArrayType.dataType for item in outputs}, output_names
        )
        result = compiled.predict(feed)
        parity = {n: difference(result[n], e) for n, e in expected.items()}
        print(f"  {unit.name}: largest difference from PyTorch FP32 {parity}")
        if "state_in" in feed:
            # A second call with the same inputs gives the noise of the device.
            again = compiled.predict(feed)
            other = compiled.predict({**feed, "state_in": feed["state_in"] * 0.5})
            for n in output_names:
                try:
                    check_state(result[n], again[n], other[n])
                except ValueError as error:
                    raise ValueError(f"{name}, {unit.name}, {n}: {error}") from error
                print(f"  {unit.name}: {n} depends on state_in: True")
        usage = devices(compiled.get_compiled_model_path(), unit)
        print(f"  {unit.name}: operations {dict(sorted(usage.items()))}")


MANIFEST = ".export.json"
MODEL_NAMES = {f"{name}.{suffix}" for name in GRAPHS for suffix in ("mlmodelc", "mlpackage")}


def inventory(directory: Path) -> str:
    """Include empty directories and reject links, special files and missing packages."""
    items = {item.name for item in directory.iterdir() if item.name != MANIFEST}
    if items != MODEL_NAMES or any(
        not (directory / name).is_dir(follow_symlinks=False) for name in items
    ):
        raise ValueError("Incomplete proxy export or unrelated files")
    entries: dict[str, str | None] = {}

    def visit(folder: Path) -> None:
        for item in folder.iterdir():
            key = str(item.relative_to(directory))
            if key == MANIFEST:
                continue
            if item.is_dir(follow_symlinks=False):
                entries[key] = None
                visit(item)
            elif item.is_file(follow_symlinks=False):
                with item.open("rb") as source:
                    entries[key] = hashlib.file_digest(source, "sha256").hexdigest()
            else:
                raise ValueError(f"Refuse to replace unrelated entry {item}")

    visit(directory)
    return json.dumps(entries, sort_keys=True) + "\n"


def replaceable(target: Path) -> bool:
    if not target.is_dir(follow_symlinks=False):
        return False
    if not any(target.iterdir()):
        return True
    manifest = target / MANIFEST
    return (
        manifest.is_file(follow_symlinks=False)
        and manifest.read_bytes() == inventory(target).encode()
    )


@contextmanager
def staged_export(target: Path) -> Iterator[Path]:
    """Keep the previous models until the complete export is ready on the same volume."""
    target.parent.mkdir(parents=True, exist_ok=True)
    stage = Path(tempfile.mkdtemp(prefix=f".{target.name}-", dir=target.parent))
    cleanup = True
    try:
        yield stage
        contents = inventory(stage)
        with (stage / MANIFEST).open("x") as manifest:
            manifest.write(contents)
        if not target.exists(follow_symlinks=False):
            cleanup = False
            stage.rename(target)
            return
        if not replaceable(target):
            raise ValueError(f"Refuse to replace unrelated files in {target}")
        # Darwin sys/stdio.h: RENAME_SWAP exchanges two directories in one operation.
        swap = ctypes.CDLL(None, use_errno=True).renamex_np
        swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
        cleanup = False
        if swap(os.fsencode(stage), os.fsencode(target), 0x00000002) != 0:
            cleanup = True
            code = ctypes.get_errno()
            raise OSError(code, os.strerror(code), target)
        # A writer may have changed the previous set between the check and the swap.
        try:
            cleanup = replaceable(stage)
        except (ValueError, OSError):
            cleanup = False
        if not cleanup:
            print(f"Kept the previous set at {stage} because it changed during publication")
    finally:
        if cleanup:
            shutil.rmtree(stage)


def export(directory: Path) -> None:
    print(f"torch {torch.__version__}, coremltools {ct.__version__}")
    for name, (graph, input_names, _) in GRAPHS.items():
        torch.manual_seed(0)
        model = graph().eval()
        inputs = generator_inputs()[: len(input_names)]
        path = directory / f"{name}.mlpackage"
        parameters, macs = size(model, inputs)
        print(f"{name}: {parameters} parameters, {macs / 1e9:.2f} GMAC, {OUTPUT / path.name}")
        convert(model, inputs, GRAPHS[name][1:], path)
        report(name, path, model, inputs)
        # The host loads a compiled model. The model object owns its compiled directory.
        loaded = ct.models.MLModel(str(path))
        target = path.with_suffix(".mlmodelc")
        shutil.copytree(loaded.get_compiled_model_path(), target)


if __name__ == "__main__":
    with staged_export(OUTPUT) as stage:
        export(stage)
