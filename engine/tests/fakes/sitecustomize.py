"""The fake upscaler, injected into the real Engine process for tests.

Python imports `sitecustomize` at startup from the import path, so tests that start the
Engine with this folder on PYTHONPATH get the fake registered before the Engine runs.
The Engine itself carries no test code.

The fake is a nearest-neighbour upscaler at the Model's Native scale, registered through
`tiled()` like any tile-based implementation, for the `fake` Runtime with its own Runtime
check, and again for a second Runtime, `fake_spare`, so that a Model can have weights for
two Runtimes. Its Models (`fake_x2`, `fake_x4`) come from a Model package that the tests
install, as every Model does. Environment variables configure it:

- MINTMANCER_FAKE_OOM_ABOVE: raise OutOfMemory for tiles whose longer side exceeds this.
- MINTMANCER_FAKE_CPU_BYTES_PER_PIXEL: the CPU memory the fake's tiles are said to need
  per input pixel, so that tiled() sizes CPU tiles from it and the free memory.
- MINTMANCER_FAKE_BLUR: blur each tile with a box of this radius, in input pixels, before
  enlarging it, so that each output pixel depends on input pixels up to that far away, as a
  real Model's does. Past the tile's edges it repeats the edge pixels.
- MINTMANCER_FAKE_TILE_DELAY: seconds to sleep per tile, to give cancellation time.
- MINTMANCER_FAKE_FAIL: when set, every tile raises an unexpected error, whose message
  is the variable's value.
- MINTMANCER_FAKE_NOT_FINITE: `nan` or `inf`: every tile comes out with one such value, as a
  network whose arithmetic overflowed does.
- MINTMANCER_FAKE_CRASH: when set, every tile aborts the Engine's process, as native code
  that crashes does: nothing is cleaned up or logged.
- MINTMANCER_FAKE_NO_THREAD: when set, the first Job's thread can't be started, as when
  Windows is out of memory.
- MINTMANCER_FAKE_STDERR: text that every tile writes straight to file descriptor 2,
  as a native library would.
- MINTMANCER_FAKE_RUNTIME_BROKEN: when set, the `fake` Runtime is unavailable, as a
  Runtime that fails to import is.
- MINTMANCER_FAKE_RUNTIME_CPU_ONLY: when set, the `fake` Runtime can use only the CPU, and
  refuses every GPU as PyTorch refuses one without CUDA (`no_cuda`).
- MINTMANCER_FAKE_SPARE_RUNTIME_BROKEN: when set, the `fake_spare` Runtime is unavailable.
- MINTMANCER_FAKE_RUNTIME_RAISES: when set, the `fake` Runtime's check raises, as a
  check can fail in a way nobody planned for.
- MINTMANCER_FAKE_RUNTIME_LOADS_DLL: a DLL that the `fake` Runtime's check loads by the
  name given, with Windows' default DLL search, as a Runtime that loads a driver by bare
  name does. The check logs whether it loaded.
- MINTMANCER_FAKE_RUNTIME_STDOUT: text that the `fake` Runtime's check prints, and writes
  straight to file descriptor 1, as a library might when it is imported.
- MINTMANCER_FAKE_RUNTIME_STARTS_CHILD: when set, the `fake` Runtime's check starts a child
  process that never finishes by itself, `endless_process.py`, and leaves it running.
- MINTMANCER_FAKE_CHILD_PID_FILE: the file in which `endless_process.py`, started by the
  check above or as the Vulkan probe that hangs, writes its process id.

Two more settings are about the real Runtimes, `torch` and `ncnn`:

- MINTMANCER_FAKE_REAL_RUNTIMES: the fake upscaler stands in for both, with checks that find
  every Device usable, so that a test can see which one a Job runs on. `torch_fast`: PyTorch
  is fast on every GPU; `torch_slow`: it is slow on every GPU; `no_torch`: it is unavailable.
- MINTMANCER_FAKE_CUDA_CAPABILITY: the real PyTorch reports this compute capability, such as
  `6.1`, for every GPU, and code for it in its build.
- MINTMANCER_FAKE_CUDA_NAME: the real PyTorch reports this name for every GPU.
- MINTMANCER_FAKE_CUDA_OOM_AT_WEIGHT: the real PyTorch runs out of GPU memory, once, when it
  moves this many of a network's FP32 weights to the GPU.

Every child process that the Engine's process starts is logged just before it starts, by the
logger `fake`.

Two of the fixed tools the Engine starts can be replaced too, so that tests can give it
hardware this machine doesn't have. The Engine's command line for them is rewritten to
run a script in this folder instead:

- MINTMANCER_FAKE_VULKAN_PROBE: the Vulkan probe is `vulkan_probe.py`, which crashes
  (`crash`), hangs (`hang`) or writes the probe output in the file this names.
- MINTMANCER_FAKE_NVIDIA_SMI: nvidia-smi is `nvidia_smi.py`, which writes the text in the
  file this names. The Engine runs nvidia-smi only when the real one is installed.
"""

import ctypes
import logging
import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import numpy as np

from mintmancer_engine.architectures import (
    REGISTRY,
    RUNTIME_CHECKS,
    DeviceFacts,
    DeviceReason,
    Model,
    OutOfMemory,
    RuntimeReport,
    tiled,
)

ARCHITECTURE = "fake_nearest"
RUNTIME = "fake"
SPARE_RUNTIME = "fake_spare"


class FakeNearestTiles:
    def __init__(self) -> None:
        self.scale = 0
        self.oom_above = int(os.environ.get("MINTMANCER_FAKE_OOM_ABOVE", "0")) or None
        self.blur = int(os.environ.get("MINTMANCER_FAKE_BLUR", "0"))
        self.delay = float(os.environ.get("MINTMANCER_FAKE_TILE_DELAY", "0"))
        self.fail = os.environ.get("MINTMANCER_FAKE_FAIL")
        self.stderr = os.environ.get("MINTMANCER_FAKE_STDERR")
        self.not_finite = os.environ.get("MINTMANCER_FAKE_NOT_FINITE")

    def load(self, model: Model, device: DeviceFacts) -> None:
        self.scale = model.native_scale

    def end_image(self) -> None:
        pass

    def upscale_tile(self, tile: np.ndarray) -> np.ndarray:
        if self.stderr:
            os.write(2, self.stderr.encode("utf-8") + b"\n")
        if "MINTMANCER_FAKE_CRASH" in os.environ:
            os.abort()
        if self.fail:
            raise RuntimeError(f"the fake upscaler was told to fail: {self.fail}")
        if self.oom_above is not None and max(tile.shape[:2]) > self.oom_above:
            raise OutOfMemory
        if self.delay:
            time.sleep(self.delay)
        if self.blur:
            tile = box_blur(tile, self.blur)
        result = tile.repeat(self.scale, axis=0).repeat(self.scale, axis=1)
        if self.not_finite:
            result[0, 0, 0] = float(self.not_finite)
        return result


def box_blur(image: np.ndarray, radius: int) -> np.ndarray:
    """The mean of the pixels up to `radius` away on each axis, repeating the edge pixels."""
    size = 2 * radius + 1
    for axis in (0, 1):
        around = [(0, 0)] * image.ndim
        around[axis] = (radius + 1, radius)
        total = np.pad(image.astype(np.float64), around, mode="edge").cumsum(axis=axis)
        ends = np.take(total, range(size, total.shape[axis]), axis=axis)
        starts = np.take(total, range(total.shape[axis] - size), axis=axis)
        image = (ends - starts) / size
    return image.astype(np.float32)


def fake_runtime_works(devices) -> RuntimeReport:
    banner = os.environ.get("MINTMANCER_FAKE_RUNTIME_STDOUT")
    if banner:
        print(f"print: {banner}", flush=True)  # noqa: T201  # what a noisy library does
        os.write(1, f"fd 1: {banner}\n".encode())
    if "MINTMANCER_FAKE_RUNTIME_RAISES" in os.environ:
        raise RuntimeError("the fake Runtime's check was told to raise")
    if "MINTMANCER_FAKE_RUNTIME_STARTS_CHILD" in os.environ:
        subprocess.Popen(
            [sys.executable, "-I", str(_FAKES / "endless_process.py")],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    dll = os.environ.get("MINTMANCER_FAKE_RUNTIME_LOADS_DLL")
    if dll:
        try:
            ctypes.WinDLL(dll, winmode=0)  # LoadLibraryExW with no search flags
            logging.getLogger("fake").info("Fake Runtime: %s loaded", dll)
        except OSError:
            logging.getLogger("fake").info("Fake Runtime: %s not found", dll)
    if "MINTMANCER_FAKE_RUNTIME_BROKEN" in os.environ:
        return RuntimeReport(available=False)
    refused = {}
    if "MINTMANCER_FAKE_RUNTIME_CPU_ONLY" in os.environ:
        refused = {d.id: DeviceReason("no_cuda") for d in devices if d.kind != "cpu"}
    return RuntimeReport(available=True, refused=refused)


def fake_spare_runtime_works(devices) -> RuntimeReport:
    return RuntimeReport(available="MINTMANCER_FAKE_SPARE_RUNTIME_BROKEN" not in os.environ)


_FAKES = Path(__file__).resolve().parent
_PROBE_MODULE = "mintmancer_engine.devices.vulkan_probe"
_run = subprocess.run


def _log_child_processes(event, args):
    if event == "subprocess.Popen":
        logging.getLogger("fake").info("Child process: %s", args[1])


sys.addaudithook(_log_child_processes)


def _run_fake_tools(args, *more, **options):
    """subprocess.run, with the Vulkan probe and nvidia-smi replaced when the tests say so."""
    probe = os.environ.get("MINTMANCER_FAKE_VULKAN_PROBE")
    smi = os.environ.get("MINTMANCER_FAKE_NVIDIA_SMI")
    if isinstance(args, list) and args[-2:] == ["-m", _PROBE_MODULE] and probe:
        args = [sys.executable, "-I", str(_FAKES / "vulkan_probe.py"), probe]
    elif isinstance(args, list) and Path(str(args[0])).name.lower() == "nvidia-smi.exe" and smi:
        args = [sys.executable, "-I", str(_FAKES / "nvidia_smi.py"), smi]
    return _run(args, *more, **options)


subprocess.run = _run_fake_tools
_BYTES_PER_PIXEL = {
    "gpu": 16 * 1024,
    "cpu": int(os.environ.get("MINTMANCER_FAKE_CPU_BYTES_PER_PIXEL", 16 * 1024)),
}
# On a GPU, the `fake` Runtime's memory is read as Vulkan's, as ncnn's is; the spare
# Runtime's isn't, as PyTorch's on CUDA isn't.
REGISTRY[(ARCHITECTURE, RUNTIME)] = tiled(
    FakeNearestTiles, bytes_per_pixel=_BYTES_PER_PIXEL, vulkan=True
)
REGISTRY[(ARCHITECTURE, SPARE_RUNTIME)] = tiled(FakeNearestTiles, bytes_per_pixel=_BYTES_PER_PIXEL)
RUNTIME_CHECKS[RUNTIME] = fake_runtime_works
RUNTIME_CHECKS[SPARE_RUNTIME] = fake_spare_runtime_works


def _stand_in_for_the_real_runtimes(torch: str) -> None:
    def torch_check(devices) -> RuntimeReport:
        gpus = frozenset(d.id for d in devices if d.kind != "cpu")
        return RuntimeReport(
            available=torch != "no_torch", slow=gpus if torch == "torch_slow" else frozenset()
        )

    RUNTIME_CHECKS["torch"] = torch_check
    RUNTIME_CHECKS["ncnn"] = lambda devices: RuntimeReport(available=True)
    for runtime in ("torch", "ncnn"):
        REGISTRY[(ARCHITECTURE, runtime)] = tiled(
            FakeNearestTiles, bytes_per_pixel=_BYTES_PER_PIXEL
        )


def _report_cuda_gpus_as(capability: str | None, name: str | None) -> None:
    import torch

    real = torch.cuda.get_device_properties

    def properties(device=None):
        found = real(device)
        major, minor = (
            (found.major, found.minor) if capability is None else map(int, capability.split("."))
        )
        return SimpleNamespace(uuid=found.uuid, name=name or found.name, major=major, minor=minor)

    torch.cuda.get_device_properties = properties
    if capability is not None:
        torch.cuda.get_arch_list = lambda: [f"sm_{capability.replace('.', '')}"]


def _fail_to_start_the_first_job_thread() -> None:
    real = threading.Thread.start
    failed = False

    def start(self):
        nonlocal failed
        if self.name.startswith("job-") and not failed:
            failed = True
            raise RuntimeError("can't start new thread")
        real(self)

    threading.Thread.start = start


def _run_out_of_memory_at_weight(number: int) -> None:
    import torch

    real = torch.Tensor.to
    seen = 0

    def to(self, *args, **kwargs):
        nonlocal seen
        # A weight of a convolution, not an image.
        if self.dtype == torch.float32 and self.dim() == 4 and max(self.shape[2:]) <= 3:
            seen += 1
            if seen == number:
                raise torch.cuda.OutOfMemoryError("the fake ran out of GPU memory")
        return real(self, *args, **kwargs)

    torch.Tensor.to = to


if "MINTMANCER_FAKE_NO_THREAD" in os.environ:
    _fail_to_start_the_first_job_thread()
if "MINTMANCER_FAKE_CUDA_OOM_AT_WEIGHT" in os.environ:
    _run_out_of_memory_at_weight(int(os.environ["MINTMANCER_FAKE_CUDA_OOM_AT_WEIGHT"]))
if "MINTMANCER_FAKE_REAL_RUNTIMES" in os.environ:
    _stand_in_for_the_real_runtimes(os.environ["MINTMANCER_FAKE_REAL_RUNTIMES"])
if {"MINTMANCER_FAKE_CUDA_CAPABILITY", "MINTMANCER_FAKE_CUDA_NAME"} & os.environ.keys():
    _report_cuda_gpus_as(
        os.environ.get("MINTMANCER_FAKE_CUDA_CAPABILITY"),
        os.environ.get("MINTMANCER_FAKE_CUDA_NAME"),
    )
