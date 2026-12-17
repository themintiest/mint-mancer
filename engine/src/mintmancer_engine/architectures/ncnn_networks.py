"""What tile-based implementations on ncnn share: loading a network on its Device with memory
pools of its own, running it on an array, and letting go of every network before ncnn's GPU
instance at exit.

ncnn is imported only inside these functions, so the Engine starts without it.
"""

import atexit
import gc
import logging
import threading
import weakref
from collections.abc import Iterator
from contextlib import contextmanager
from typing import Any

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Model, OutOfMemory
from mintmancer_engine.devices import GPU, vulkan_order

logger = logging.getLogger(__name__)

# What `Extractor.extract` returns when an allocation failed, on Vulkan or on the CPU.
_ALLOCATION_FAILED = -100

_lock = threading.Lock()
_networks: "weakref.WeakSet[NcnnNetwork]" = weakref.WeakSet()
_used_gpu = False
_release_registered = False


class NcnnNetwork:
    """One ncnn network, loaded on one Device, with memory pools of its own.

    ncnn keeps the memory a network used for reuse, and over a whole image its pools grow
    to about twice what a single tile needs, since tiles of different sizes add buffers of
    their own. On the CPU the pools are emptied after every tile, which costs little; on
    Vulkan, where it costs a fifth of the speed, once per image.
    """

    def __init__(self, model: Model, device: DeviceFacts) -> None:
        import ncnn  # pyright: ignore[reportMissingImports]  # from a Runtime package

        param, weights = _weights_files(model)
        net = ncnn.Net()
        self._gpu = device.kind == GPU
        if self._gpu:
            index = gpu_index(ncnn, device.id)
            vulkan = ncnn.get_gpu_device(index)
            _register_release(uses_gpu=True)
            blobs, staging = ncnn.VkBlobAllocator(vulkan), ncnn.VkStagingAllocator(vulkan)
            net.opt.use_vulkan_compute = True
            net.set_vulkan_device(index)
            net.opt.blob_vkallocator = blobs
            net.opt.workspace_vkallocator = blobs
            net.opt.staging_vkallocator = staging
            self._pools: list[Any] = [blobs, staging]
        else:
            _register_release(uses_gpu=False)
            blobs, workspace = ncnn.UnlockedPoolAllocator(), ncnn.PoolAllocator()
            net.opt.use_vulkan_compute = False
            # FP32 on the CPU, as PyTorch: ncnn turns FP16 and BF16 on where the CPU has
            # them, which made its output depend on the CPU that ran it.
            net.opt.use_fp16_packed = False
            net.opt.use_fp16_storage = False
            net.opt.use_fp16_arithmetic = False
            net.opt.use_bf16_storage = False
            net.opt.blob_allocator = blobs
            net.opt.workspace_allocator = workspace
            self._pools = [blobs, workspace]
        self._net: Any = net
        with _lock:
            _networks.add(self)
        if net.load_param(str(param)) != 0 or net.load_model(str(weights)) != 0:
            raise ValueError(f"ncnn couldn't load the weights of {model.id}")
        # ncnn turns off the FP16 options a GPU doesn't support as it loads a network. Its
        # FP32 path on Vulkan gave wrong output, so a GPU left with neither FP16 storage
        # nor FP16 arithmetic doesn't run it. The Runtime check refuses such GPUs already;
        # this catches a driver that reports otherwise once the network is on it.
        if self._gpu and not (net.opt.use_fp16_storage or net.opt.use_fp16_arithmetic):
            raise RuntimeError(f"ncnn has no FP16 on GPU {device.id}")
        logger.info(
            "ncnn network loaded on %s (FP16 packing %s, storage %s, arithmetic %s; "
            "BF16 storage %s)",
            device.id,
            net.opt.use_fp16_packed,
            net.opt.use_fp16_storage,
            net.opt.use_fp16_arithmetic,
            net.opt.use_bf16_storage,
        )

    def run(self, input_name: str, output_name: str, array: np.ndarray) -> np.ndarray:
        """The network's output blob `output_name` for `array` as its input `input_name`.
        Raises OutOfMemory when ncnn couldn't allocate memory for it."""
        if self._net is None:
            raise RuntimeError("the ncnn network has been released")
        import ncnn  # pyright: ignore[reportMissingImports]  # from a Runtime package

        with borrowed_mat(ncnn, array) as mat:
            extractor = self._net.create_extractor()
            extractor.input(input_name, mat)
            code, output = extractor.extract(output_name)
            result = np.array(output) if code == 0 else None
            # The output and the extractor hold buffers from the pools: let go of them
            # before the pools are emptied.
            del output, extractor
        if code == _ALLOCATION_FAILED:
            # So that the smaller tiles tried next don't meet this tile's buffers.
            self.empty_pools()
            raise OutOfMemory
        if result is None:
            raise RuntimeError(f"ncnn's extract returned {code}")
        if not self._gpu:
            self.empty_pools()
        return result

    def end_image(self) -> None:
        self.empty_pools()

    def empty_pools(self) -> None:
        for pool in self._pools:
            pool.clear()

    def __del__(self) -> None:
        # Dropped with the Model it ran (when the Engine loads another), the network goes
        # before its pools.
        self._net = None

    def release(self) -> None:
        """Let go of the network and then of its pools, in that order: a pool freed while a
        network still holds its buffers ends the process."""
        if self._net is None:
            return
        self._net.clear()
        self._net = None
        gc.collect()
        self.empty_pools()
        self._pools = []


@contextmanager
def borrowed_mat(ncnn: Any, array: np.ndarray) -> Iterator[Any]:  # noqa: ANN401  # ncnn types
    """An `ncnn.Mat` over `array`, for the duration of the `with` block.

    `ncnn.Mat(ndarray)` borrows the array's memory without keeping a reference to it, so an
    array that goes away first leaves the Mat reading freed memory. Every Mat made from an
    array is made here, and the array is kept alive until the block ends.
    """
    kept = np.ascontiguousarray(array, dtype=np.float32)
    mat = ncnn.Mat(kept)
    try:
        yield mat
    finally:
        del mat
        del kept


def gpu_index(ncnn: Any, device_id: str) -> int:  # noqa: ANN401  # the ncnn module
    """ncnn's index of the GPU whose Vulkan `deviceUUID` is `device_id`.

    ncnn numbers GPUs in the loader's enumeration order, skipping none, and says nothing of
    their UUIDs; the Engine's own Vulkan instance gives the same order with the UUIDs. The
    GPU that ncnn finds at that index must have the same vendor, device and name.
    """
    order = vulkan_order()
    index = next((i for i, gpu in enumerate(order) if gpu.uuid == device_id), None)
    if index is None or index >= ncnn.get_gpu_count():
        raise LookupError(f"ncnn has no GPU {device_id}")
    expected, found = order[index], ncnn.get_gpu_info(index)
    if (found.vendor_id(), found.device_id(), found.device_name()) != (
        expected.vendor_id,
        expected.device_id,
        expected.name,
    ):
        raise LookupError(
            f"ncnn's GPU {index} is {found.device_name()!r}, expected {expected.name!r}"
        )
    return index


def _weights_files(model: Model) -> tuple[Any, Any]:
    """The network's structure (`.param`) and weights (`.bin`) files."""
    by_suffix = {weights.path.suffix: weights.path for weights in model.weights}
    if len(model.weights) != 2 or set(by_suffix) != {".param", ".bin"}:
        raise ValueError("an ncnn Model has one .param and one .bin file")
    return by_suffix[".param"], by_suffix[".bin"]


def _register_release(*, uses_gpu: bool) -> None:
    global _used_gpu, _release_registered
    with _lock:
        _used_gpu = _used_gpu or uses_gpu
        if not _release_registered:
            atexit.register(_release_all)
            _release_registered = True


def _release_all() -> None:
    """At exit, after the Job thread has ended: let go of every network and its pools, then
    of ncnn's GPU instance. ncnn destroys its instance itself only later, too late for
    some drivers, which then crash the process on its way out."""
    with _lock:
        networks = list(_networks)
        used_gpu = _used_gpu
    for network in networks:
        network.release()
    del networks
    gc.collect()
    if used_gpu:
        import ncnn  # pyright: ignore[reportMissingImports]  # from a Runtime package

        ncnn.destroy_gpu_instance()
        logger.info("ncnn's GPU instance destroyed")
