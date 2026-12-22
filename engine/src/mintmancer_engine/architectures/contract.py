"""The upscaling contract: how an upscaling Task runs a Model, whatever its Runtime."""

from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

import numpy as np
from numpy.typing import NDArray

# An image in memory: float32, height x width x channels, values from 0 to 1.
type Image = NDArray[np.float32]


@dataclass(frozen=True)
class WeightsFile:
    """One file of a Model's weights, and its SHA-256 from its Model package's manifest."""

    path: Path
    sha256: str


@dataclass(frozen=True)
class Model:
    """One Model as it runs on one Runtime: enough to find and run its implementation.

    It comes from the Model's Model package, which can give the Model weights for several
    Runtimes; `weights` are the files of `runtime` only, for example one `.pth` for PyTorch,
    or a `.param` and a `.bin` for ncnn. The Model cache checks every one of them against its
    checksum before an implementation loads them, so an implementation doesn't check them
    again.
    """

    id: str
    architecture: str
    runtime: str
    native_scale: int
    weights: tuple[WeightsFile, ...]


@dataclass(frozen=True)
class DeviceFacts:
    """The Device a Model runs on, as plain data: the hardware, whatever Runtime reaches it.

    `id` is a GPU's Vulkan `deviceUUID`, or `cpu`; each Runtime maps it to its own way of
    naming the Device. `kind` is `gpu` or `cpu`. `free_memory_bytes` is a snapshot taken
    before the Job: free GPU memory, or available RAM for the CPU (None when unknown). It is
    a hint for sizing work, not a guarantee.
    """

    id: str
    kind: str
    free_memory_bytes: int | None = None


class Context(Protocol):
    """What an implementation may ask of the Job that runs it."""

    @property
    def device(self) -> DeviceFacts:
        """The Job's Device, with its free memory when the Job started. A loaded Model can
        serve many Jobs, so size work from this, not from the Device given to `load`."""
        ...

    def report(self, done: int, total: int) -> None:
        """Report progress in units of the implementation's choosing."""
        ...

    def raise_if_cancelled(self) -> None:
        """Raise if the Job was cancelled. Call it at every point where stopping is cheap."""
        ...


class Cancelled(Exception):
    """The Job was cancelled: what `Context.raise_if_cancelled` raises."""


class OutOfMemory(Exception):
    """The Device ran out of memory, after any back-off the implementation does itself."""


class MemoryPerPixelRaised(Exception):
    """A TileUpscaler gave up on a tile because it needs more memory per pixel from now on, so
    its tiles must be sized again. The tile wasn't upscaled."""


class NonFiniteOutput(Exception):
    """A network's output holds NaN or infinity, which would be written as black or white: its
    arithmetic overflowed, or its weights are faulty."""


class ImageUpscaler(Protocol):
    """One Model on one Device, upscaling whole images at the Model's Native scale."""

    def load(self, model: Model, device: DeviceFacts) -> None: ...

    def upscale(self, image: Image, ctx: Context) -> Image:
        """Return `image` enlarged by the Native scale. May raise OutOfMemory."""
        ...


type UpscalerFactory = Callable[[], ImageUpscaler]
