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
    Model,
    NonFiniteOutput,
    OutOfMemory,
)
from mintmancer_engine.devices import GPU

logger = logging.getLogger(__name__)

# The lowest CUDA compute capability (major, minor) whose GPUs are fast in FP16: Volta's.
FAST_FP16_CAPABILITY = (7, 0)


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
    """Whether the GPU `device_id` computes faster in FP16 than in FP32: NVIDIA's GPUs do from
    compute capability FAST_FP16_CAPABILITY on. Older ones have FP16 that gains nothing."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    properties = torch.cuda.get_device_properties(cuda_device(device_id))
    return (properties.major, properties.minor) >= FAST_FP16_CAPABILITY


@dataclass(frozen=True)
class TorchBytesPerPixel:
    """A Model's Device memory per input pixel of a tile on PyTorch: on a GPU in FP16, on a GPU
    in FP32, and on the CPU. Called with a Device, it gives the figure for the precision that
    TorchNetwork uses there."""

    gpu_fp16: int
    gpu_fp32: int
    cpu: int

    def __call__(self, device: DeviceFacts) -> int:
        if device.kind != GPU:
            return self.cpu
        return self.gpu_fp16 if has_fast_fp16(device.id) else self.gpu_fp32


class TorchNetwork:
    """A network on its Device, ready to run tiles: in FP16 with channels-last memory, the
    fastest measured, on a GPU with fast FP16, and in FP32 on any other GPU and on the CPU.

    FP16 holds values up to 65504 only, and some GPUs' drivers compute it wrongly. A tile
    whose output isn't finite in FP16 is run again in FP32, and the network stays in FP32
    from then on. `torch.backends.cudnn.benchmark` stays off: its choices are kept per thread
    and tile shape, and both change from Job to Job.
    """

    def __init__(self, net: Any, device: DeviceFacts, bytes_per_pixel: TorchBytesPerPixel) -> None:  # noqa: ANN401  # a torch.nn.Module
        """Raises OutOfMemory when the network doesn't fit on the Device."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        on_gpu = device.kind == GPU
        self._device = cuda_device(device.id) if on_gpu else torch.device("cpu")
        self._fp16 = on_gpu and has_fast_fp16(device.id)
        self._fell_back = False
        self._fp32_bytes_per_pixel = bytes_per_pixel.gpu_fp32
        net = net.eval().requires_grad_(False)
        if self._fp16:
            net = net.half().to(memory_format=torch.channels_last)
        try:
            self._net = net.to(self._device)
        except torch.cuda.OutOfMemoryError as error:
            raise OutOfMemory from error
        logger.info(
            "PyTorch network loaded on %s in %s", device.id, "FP16" if self._fp16 else "FP32"
        )

    def run(self, tile: Image) -> Image:
        """The network's output for `tile`, clipped to 0 to 1. Raises OutOfMemory when it
        doesn't fit, and NonFiniteOutput when it isn't finite in FP32 either."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        with running_tile(self._device), torch.inference_mode():
            x = torch.from_numpy(tile).permute(2, 0, 1).unsqueeze(0).to(self._device)
            y = self._run_fp16(x) if self._fp16 else None
            if y is None:
                if self._fell_back:
                    self._require_fp32_memory(tile.shape[0] * tile.shape[1])
                y = self._net(x)
                if not torch.isfinite(y).all():
                    raise NonFiniteOutput("PyTorch's output holds NaN or infinity in FP32")
            result = y.clamp_(0, 1).squeeze(0).permute(1, 2, 0).cpu().numpy()
        return np.ascontiguousarray(result, dtype=np.float32)

    def _run_fp16(self, x: Any) -> Any:  # noqa: ANN401  # torch.Tensor
        """The output in FP32 of a run in FP16, or None, with the network now in FP32, when
        that isn't finite."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        y = self._net(x.half().contiguous(memory_format=torch.channels_last)).float()
        if torch.isfinite(y).all():
            return y
        logger.warning("A tile's output isn't finite in FP16; running it again in FP32")
        self._net.float()
        self._fp16 = False
        self._fell_back = True
        return None

    def _require_fp32_memory(self, pixels: int) -> None:
        """Raise OutOfMemory unless a tile of `pixels` fits in the free memory in FP32. Tiles
        sized for FP16 may not, and Windows lets PyTorch spill into system memory, which is
        very slow, instead of failing."""
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        torch.cuda.empty_cache()
        free, _ = torch.cuda.mem_get_info(self._device)
        if pixels * self._fp32_bytes_per_pixel > free:
            raise OutOfMemory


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
