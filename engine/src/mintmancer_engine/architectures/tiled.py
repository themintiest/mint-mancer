"""The `tiled()` adapter: an ImageUpscaler built from an implementation that upscales tiles.

The adapter owns everything about tiles: splitting the image, the overlap that hides
seams, the initial tile size, and halving the tile size when the Device runs out of
memory. Progress is counted in input pixels, and cancellation is checked before each tile.
It logs one line for each image it finishes: its tile sizes, its tiles, and the memory its
largest tile took (see `peak_memory`).
"""

import logging
import math
from collections import deque
from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass
from typing import Protocol

import numpy as np

from mintmancer_engine.architectures.contract import (
    Context,
    DeviceFacts,
    Image,
    ImageUpscaler,
    Model,
    OutOfMemory,
    UpscalerFactory,
)
from mintmancer_engine.architectures.peak_memory import PeakMemory

logger = logging.getLogger(__name__)

# Pixels of context added on each side of a tile and cropped off after upscaling, so that
# the Model sees past every tile edge and the joins don't show.
OVERLAP = 10
# Tile sides, in input pixels.
MIN_TILE = 32
MAX_TILE = 1024
# The largest tile on the CPU, where a tile takes seconds: a moderate size keeps progress
# moving and cancellation prompt. Smaller when the free memory needs it.
CPU_TILE = 256
# Share of a Device's free memory a tile may plan to use. The rest absorbs the estimate's
# error and whatever else is using the Device.
MEMORY_SHARE = 0.5
# A generic estimate of Device memory used per input pixel of a tile. An implementation
# that knows better passes its own to tiled().
DEFAULT_BYTES_PER_PIXEL = 16 * 1024

# Device memory per input pixel of a tile: one figure for every Device, or one for each
# Device kind (`gpu`, `cpu`).
type BytesPerPixel = int | Mapping[str, int]


class TileUpscaler(Protocol):
    """An implementation that upscales one tile at a time at the Model's Native scale."""

    def load(self, model: Model, device: DeviceFacts) -> None: ...

    def upscale_tile(self, tile: Image) -> Image:
        """Return `tile` enlarged by the Native scale. Raise OutOfMemory when it doesn't fit."""
        ...

    def end_image(self) -> None:
        """Called after the last tile of each image, whether it was done, failed or was
        cancelled: let go of memory kept for the image's tiles."""
        ...


def tiled(
    factory: Callable[[], TileUpscaler],
    *,
    bytes_per_pixel: BytesPerPixel = DEFAULT_BYTES_PER_PIXEL,
    vulkan: bool = False,
) -> UpscalerFactory:
    """Register a TileUpscaler as an ImageUpscaler. Its tiles are sized from the Job's
    snapshot of the Device's free memory and `bytes_per_pixel`. `vulkan` says that it
    reaches a GPU through Vulkan, so that Vulkan's reading of the GPU's memory counts what
    its tiles use."""

    def make() -> ImageUpscaler:
        return _Tiled(factory(), bytes_per_pixel, vulkan=vulkan)

    return make


def initial_tile_size(device: DeviceFacts, bytes_per_pixel: BytesPerPixel) -> int:
    largest = CPU_TILE if device.kind == "cpu" else MAX_TILE
    if device.free_memory_bytes is None:
        return min(largest, CPU_TILE)
    per_pixel = (
        bytes_per_pixel
        if isinstance(bytes_per_pixel, int)
        else bytes_per_pixel.get(device.kind, DEFAULT_BYTES_PER_PIXEL)
    )
    side = math.isqrt(int(device.free_memory_bytes * MEMORY_SHARE) // per_pixel)
    return max(MIN_TILE, min(largest, side))


@dataclass
class _Tiling:
    """How an image was tiled: the tile size after any back-off, the tiles that were
    upscaled, and the largest one's input size with its context, width x height."""

    final_tile: int
    count: int = 0
    largest: tuple[int, int] = (0, 0)

    def add(self, width: int, height: int) -> None:
        self.count += 1
        if width * height > self.largest[0] * self.largest[1]:
            self.largest = (width, height)


@dataclass(frozen=True)
class _Region:
    """A rectangle of the input image: x0 <= x < x1, y0 <= y < y1."""

    x0: int
    y0: int
    x1: int
    y1: int

    @property
    def area(self) -> int:
        return (self.x1 - self.x0) * (self.y1 - self.y0)

    def longest_side(self) -> int:
        return max(self.x1 - self.x0, self.y1 - self.y0)

    def split(self, tile: int) -> Iterator["_Region"]:
        for y in range(self.y0, self.y1, tile):
            for x in range(self.x0, self.x1, tile):
                yield _Region(x, y, min(x + tile, self.x1), min(y + tile, self.y1))


class _Tiled:
    def __init__(
        self, tiles: TileUpscaler, bytes_per_pixel: BytesPerPixel, *, vulkan: bool
    ) -> None:
        self._tiles = tiles
        self._bytes_per_pixel = bytes_per_pixel
        self._vulkan = vulkan
        self._scale = 0

    def load(self, model: Model, device: DeviceFacts) -> None:
        self._tiles.load(model, device)
        self._scale = model.native_scale

    def upscale(self, image: Image, ctx: Context) -> Image:
        height, width, channels = image.shape
        scale = self._scale
        output = np.empty((height * scale, width * scale, channels), dtype=np.float32)
        # Sized for each Job's own snapshot of free memory: what other programs use can
        # change between the Jobs of one loaded Model.
        tile = initial_tile_size(ctx.device, self._bytes_per_pixel)
        tiling = _Tiling(final_tile=tile)
        memory = PeakMemory(ctx.device, vulkan=self._vulkan)
        try:
            self._upscale_regions(image, output, ctx, tiling, memory)
        finally:
            self._tiles.end_image()
        width, height = tiling.largest
        logger.info(
            "Tiled: tile size %s px, final %s px; %s %s; largest tile %sx%s px; %s",
            tile,
            tiling.final_tile,
            tiling.count,
            "tile" if tiling.count == 1 else "tiles",
            width,
            height,
            memory.summary(width * height),
        )
        return output

    def _upscale_regions(
        self, image: Image, output: Image, ctx: Context, tiling: _Tiling, memory: PeakMemory
    ) -> None:
        height, width = image.shape[:2]
        total = height * width
        done = 0
        pending = deque([_Region(0, 0, width, height)])
        while pending:
            ctx.raise_if_cancelled()
            region = pending.popleft()
            tile = tiling.final_tile
            if region.longest_side() > tile:
                pending.extendleft(reversed(list(region.split(tile))))
                continue
            try:
                tiling.add(*self._upscale_region(image, output, region))
            except OutOfMemory:
                smaller = min(tile, region.longest_side()) // 2
                if smaller < MIN_TILE:
                    logger.warning("Out of memory at the smallest tile size, %s px", tile)
                    raise
                logger.info("Out of memory at tile size %s px; retrying at %s px", tile, smaller)
                tiling.final_tile = smaller
                pending.appendleft(region)
                continue
            memory.after_tile()
            done += region.area
            ctx.report(done, total)

    def _upscale_region(self, image: Image, output: Image, region: _Region) -> tuple[int, int]:
        """Upscale `region` into `output`; return its tile's input width and height."""
        height, width = image.shape[:2]
        scale = self._scale
        # The tile is the region plus up to OVERLAP pixels of context on each side.
        px0, py0 = max(region.x0 - OVERLAP, 0), max(region.y0 - OVERLAP, 0)
        px1, py1 = min(region.x1 + OVERLAP, width), min(region.y1 + OVERLAP, height)
        tile = np.ascontiguousarray(image[py0:py1, px0:px1])
        result = self._tiles.upscale_tile(tile)
        expected = ((py1 - py0) * scale, (px1 - px0) * scale, image.shape[2])
        if result.shape != expected:
            raise ValueError(f"upscale_tile returned shape {result.shape}, expected {expected}")
        output[region.y0 * scale : region.y1 * scale, region.x0 * scale : region.x1 * scale] = (
            result[
                (region.y0 - py0) * scale : (region.y1 - py0) * scale,
                (region.x0 - px0) * scale : (region.x1 - px0) * scale,
            ]
        )
        return px1 - px0, py1 - py0
