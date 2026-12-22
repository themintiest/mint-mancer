"""What the tile-based implementations on PyTorch share: reading a network's weights,
putting the network on its Device in the precision that suits it, and running tiles there.

PyTorch is imported only inside these functions, so the Engine starts without it.
"""

import logging
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any

import numpy as np

from mintmancer_engine.architectures.contract import (
    DeviceFacts,
    Image,
    MemoryPerPixelRaised,
    Model,
    NonFiniteOutput,
    OutOfMemory,
)
from mintmancer_engine.devices import GPU

logger = logging.getLogger(__name__)

# The lowest CUDA compute capability (major, minor) whose GPUs are fast in FP16: Volta's.
FAST_FP16_CAPABILITY = (7, 0)
# In the names, in lower case, of GPUs above it that give NaN in FP16 on PyTorch: the GeForce
# GTX 16 series, laptop models included. Workstation cards with the same chips, such as the
# T600, are found out by their first tile (`_faulty_fp16`).
_FAULTY_FP16_NAME = "gtx 16"

# The GPUs on which, since the Engine started, a tile was finite in FP32 but not in FP16.
# Every network loaded there later starts in FP32.
_faulty_fp16: set[str] = set()


def read_network_weights(model: Model) -> Mapping[str, Any]:
    """The network's weights in the Model's one checkpoint file, loaded with
    `weights_only=True`, so nothing in it is unpickled. In a BasicSR checkpoint they are
    `params_ema` when there is one, as Real-ESRGAN prefers, else `params`; any other
    checkpoint is the weights themselves."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    if len(model.weights) != 1:
        raise ValueError(f"a PyTorch Model has one weights file, not {len(model.weights)}")
    checkpoint = torch.load(model.weights[0].path, map_location="cpu", weights_only=True)
    for key in ("params_ema", "params"):
        if key in checkpoint:
            return checkpoint[key]
    return checkpoint


def has_fast_fp16(device_id: str) -> bool:
    """Whether the GPU `device_id` computes faster in FP16 than in FP32, and correctly: NVIDIA's
    GPUs do from compute capability FAST_FP16_CAPABILITY on, except those known, or found
    since the Engine started, to be faulty. Older ones have FP16 that gains nothing."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    properties = torch.cuda.get_device_properties(cuda_device(device_id))
    return (
        (properties.major, properties.minor) >= FAST_FP16_CAPABILITY
        and _FAULTY_FP16_NAME not in properties.name.lower()
        and device_id not in _faulty_fp16
    )


@dataclass(frozen=True)
class TorchBytesPerPixel:
    """A Model's Device memory per input pixel of a tile on PyTorch: on a GPU in FP16, on a GPU
    in FP32, and on the CPU."""

    gpu_fp16: int
    gpu_fp32: int
    cpu: int


class TorchNetwork:
    """A network on its Device, ready to run tiles: in FP16 with channels-last memory, the
    fastest measured, on a GPU with fast FP16, and in FP32 on any other GPU and on the CPU.

    FP16 holds values up to 65504 only, and some GPUs' drivers compute it wrongly. A tile
    whose output isn't finite in FP16 is run again in FP32, where the network stays. If it is
    finite there, FP16 was at fault, and every network loaded on that GPU until the Engine
    restarts starts in FP32.
    `torch.backends.cudnn.benchmark` stays off: its choices are kept per thread and tile
    shape, and both change from Job to Job.
    """

    def __init__(self, net: Any, device: DeviceFacts, bytes_per_pixel: TorchBytesPerPixel) -> None:  # noqa: ANN401  # a torch.nn.Module
        """Raises OutOfMemory when the network doesn't fit on the Device."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        on_gpu = device.kind == GPU
        self._device_id = device.id
        self._device = cuda_device(device.id) if on_gpu else torch.device("cpu")
        self._fp16 = on_gpu and has_fast_fp16(device.id)
        self._left_fp16 = False
        self._bytes_per_pixel = bytes_per_pixel
        net = net.eval().requires_grad_(False)
        # The network's own weights, kept in RAM for the move to FP32: FP16 rounds them, and
        # can't hold the largest and smallest.
        self._fp32_weights: list[Any] = []
        if self._fp16:
            self._fp32_weights = [tensor.data for tensor in _tensors(net)]
            net = net.half().to(memory_format=torch.channels_last)
        try:
            self._net = net.to(self._device)
        except torch.cuda.OutOfMemoryError as error:
            raise OutOfMemory from error
        logger.info(
            "PyTorch network loaded on %s in %s", device.id, "FP16" if self._fp16 else "FP32"
        )

    @property
    def bytes_per_pixel(self) -> int:
        """What a tile takes per input pixel in the precision the network is in now."""
        if self._device.type == "cpu":
            return self._bytes_per_pixel.cpu
        return self._bytes_per_pixel.gpu_fp16 if self._fp16 else self._bytes_per_pixel.gpu_fp32

    def run(self, tile: Image) -> Image:
        """The network's output for `tile`, clipped to 0 to 1. Raises OutOfMemory when it
        doesn't fit, MemoryPerPixelRaised when it isn't finite in FP16, with the network now
        in FP32, and NonFiniteOutput when it isn't finite in FP32."""
        with running_tile(self._device):
            # In a call of its own, so that the tile's tensors are gone when its memory is
            # given back, and before the network moves to FP32.
            result = self._run(tile)
            if result is None and self._fp16:
                logger.warning("A tile's output isn't finite in FP16; running it again in FP32")
                self._move_to_fp32()
                raise MemoryPerPixelRaised
        if result is None:
            raise NonFiniteOutput("PyTorch's output holds NaN or infinity in FP32")
        if self._left_fp16:
            # Finite in FP32, so FP16 was at fault, and not the network's weights.
            _faulty_fp16.add(self._device_id)
        return result

    def _run(self, tile: Image) -> Image | None:
        """The network's output for `tile`, clipped to 0 to 1, or None when it isn't finite."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        with torch.inference_mode():
            x = torch.from_numpy(tile).permute(2, 0, 1).unsqueeze(0).to(self._device)
            if self._fp16:
                x = x.half().contiguous(memory_format=torch.channels_last)
            y = self._net(x).float()
            if not torch.isfinite(y).all():
                return None
            result = y.clamp_(0, 1).squeeze(0).permute(1, 2, 0).cpu().numpy()
        return np.ascontiguousarray(result, dtype=np.float32)

    def _move_to_fp32(self) -> None:
        """Move the whole network to FP32, or, when that runs out of memory, nothing of it: half
        moved, it would be unusable for every later tile."""
        weights = [tensor.to(self._device) for tensor in self._fp32_weights]
        for tensor, fp32 in zip(_tensors(self._net), weights, strict=True):
            tensor.data = fp32
        self._fp32_weights = []
        self._fp16 = False
        self._left_fp16 = True


def _tensors(net: Any) -> list[Any]:  # noqa: ANN401  # a torch.nn.Module
    """Every tensor of `net`: its weights and its buffers, in a fixed order."""
    return [*net.parameters(), *net.buffers()]


def cuda_device(device_id: str) -> Any:  # noqa: ANN401  # a torch.device
    """The CUDA device of the GPU whose Vulkan `deviceUUID` is `device_id`: for an NVIDIA GPU,
    the same UUID that CUDA reports. Raises LookupError when CUDA has no such GPU."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    for index in range(torch.cuda.device_count()):
        if str(torch.cuda.get_device_properties(index).uuid) == device_id:
            return torch.device("cuda", index)
    raise LookupError(f"CUDA has no GPU {device_id}")


@contextmanager
def running_tile(device: Any) -> Iterator[None]:  # noqa: ANN401  # a torch.device
    """Run one tile on `device`: PyTorch's out-of-memory error becomes OutOfMemory, and the
    memory the tile used is given back afterwards."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    try:
        yield
    except torch.cuda.OutOfMemoryError as error:
        raise OutOfMemory from error
    finally:
        if device.type == "cuda":
            # PyTorch keeps the memory a tile used for the next one. Give it back, so that
            # other programs can use it once the Job is done, and the next Job's snapshot
            # of free memory doesn't count it as used. It costs a few milliseconds per tile.
            torch.cuda.empty_cache()
