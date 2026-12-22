"""The `tiled()` adapter: an ImageUpscaler built from an implementation that upscales tiles.

The adapter owns everything about tiles: splitting the image, the overlap and the blending
that hide seams, the initial tile size, and backing off to smaller tiles, and last to less
overlap, when the Device runs out of memory. Progress is counted in input pixels, and
cancellation is checked before each tile. It logs one line for each image it finishes: its
tile sizes, its tiles, and the memory its largest tile took (see `peak_memory`).
"""

import logging
import math
from collections import deque
from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass
from typing import Protocol

import numpy as np
from numpy.typing import NDArray

from mintmancer_engine.architectures.contract import (
    Context,
    DeviceFacts,
    Image,
    ImageUpscaler,
    MemoryPerPixelRaised,
    Model,
    NonFiniteOutput,
    OutOfMemory,
    UpscalerFactory,
)
from mintmancer_engine.architectures.peak_memory import PeakMemory

logger = logging.getLogger(__name__)

# Input pixels of context added on each side of a tile, so that the Model sees past every
# tile edge. Less, but never less than BLEND, where even the smallest tile doesn't fit with
# it: seams that show a little are better than no image.
OVERLAP = 32
# How far past its own edges a tile is blended into its neighbours, in input pixels: across
# a join, one tile fades out and the next fades in over twice this. The rest of the overlap
# is cropped off after upscaling, since a tile's outermost pixels are the least accurate. A
# Model can depend on pixels farther away than OVERLAP, so two tiles still differ a little
# where they meet, and blending keeps that from showing as a line.
BLEND = 16
# Tile sides, in input pixels.
MIN_TILE = 32
MAX_TILE = 1024
# The largest tile on the CPU, where a tile takes seconds: a moderate size keeps progress
# moving and cancellation prompt. Smaller when the free memory needs it.
CPU_TILE = 256
# Share of a Device's free memory a tile may plan to use, without its context. The rest
# absorbs the context, the estimate's error and whatever else is using the Device.
MEMORY_SHARE = 0.5
# The most of it that a tile may take with its context on every side. This limit is the
# lower one only for small tiles, whose context is large next to them, and it gives way only
# to the smallest tile with the least context. Running out of memory can't be left to the
# back-off alone: not every Runtime and driver reports it.
MEMORY_SHARE_WITH_CONTEXT = 0.75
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
        """Return `tile` enlarged by the Native scale. Raise OutOfMemory when it doesn't fit,
        MemoryPerPixelRaised when it must be sized again with a higher figure per pixel, and
        NonFiniteOutput when the network's output holds NaN or infinity: clipping it
        first would hide the infinity."""
        ...

    def end_image(self) -> None:
        """Called after the last tile of each image, whether it was done, failed or was
        cancelled: let go of memory kept for the image's tiles."""
        ...


def tiled[T: TileUpscaler](
    factory: Callable[[], T],
    *,
    bytes_per_pixel: BytesPerPixel | Callable[[T], int] = DEFAULT_BYTES_PER_PIXEL,
    vulkan: bool = False,
) -> UpscalerFactory:
    """Register a TileUpscaler as an ImageUpscaler. Its tiles are sized from the Job's
    snapshot of the Device's free memory and `bytes_per_pixel`, which can be a function of
    the loaded TileUpscaler when the figure depends on how it runs. `vulkan` says that it
    reaches a GPU through Vulkan, so that Vulkan's reading of the GPU's memory counts what
    its tiles use."""

    def make() -> ImageUpscaler:
        tiles = factory()

        def current() -> BytesPerPixel:
            return bytes_per_pixel(tiles) if callable(bytes_per_pixel) else bytes_per_pixel

        return _Tiled(tiles, current, vulkan=vulkan)

    return make


def initial_tiling(device: DeviceFacts, bytes_per_pixel: BytesPerPixel) -> tuple[int, int]:
    """The tile size, and the context on each side of a tile, that an image starts with."""
    largest = CPU_TILE if device.kind == "cpu" else MAX_TILE
    free = device.free_memory_bytes
    if free is None:
        return min(largest, CPU_TILE), OVERLAP
    if isinstance(bytes_per_pixel, int):
        per_pixel = bytes_per_pixel
    else:
        per_pixel = bytes_per_pixel.get(device.kind, DEFAULT_BYTES_PER_PIXEL)

    def side(share: float) -> int:
        return math.isqrt(int(free * share) // per_pixel)

    with_context = side(MEMORY_SHARE_WITH_CONTEXT)
    tile = max(MIN_TILE, min(largest, side(MEMORY_SHARE), with_context - 2 * OVERLAP))
    return tile, max(BLEND, min(OVERLAP, (with_context - tile) // 2))


@dataclass
class _Tiling:
    """How an image was tiled: the tile size and the context on each side after any back-off,
    the tiles that were upscaled, and the largest one's input size with its context, width x
    height."""

    final_tile: int
    overlap: int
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
        self, tiles: TileUpscaler, bytes_per_pixel: Callable[[], BytesPerPixel], *, vulkan: bool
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
        # Zeros, because the tiles are added up where they are blended.
        output = np.zeros((height * scale, width * scale, channels), dtype=np.float32)
        # Sized for each Job's own snapshot of free memory: what other programs use can
        # change between the Jobs of one loaded Model.
        tile, overlap = initial_tiling(ctx.device, self._bytes_per_pixel())
        tiling = _Tiling(final_tile=tile, overlap=overlap)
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
                tiling.add(*self._upscale_region(image, output, region, tiling.overlap))
            except MemoryPerPixelRaised:
                tile, overlap = initial_tiling(ctx.device, self._bytes_per_pixel())
                tiling.final_tile = min(tiling.final_tile, tile)
                tiling.overlap = min(tiling.overlap, overlap)
                logger.info("More memory per pixel: tile size now %s px", tiling.final_tile)
                pending.appendleft(region)
                continue
            except OutOfMemory:
                failed = min(tile, region.longest_side())
                if failed > MIN_TILE:
                    smaller = max(MIN_TILE, failed // 2)
                    logger.info(
                        "Out of memory at tile size %s px; retrying at %s px", tile, smaller
                    )
                    tiling.final_tile = smaller
                elif tiling.overlap > BLEND:
                    logger.info(
                        "Out of memory at tile size %s px; retrying with %s px of context",
                        tile,
                        BLEND,
                    )
                    tiling.overlap = BLEND
                else:
                    logger.warning("Out of memory at the smallest tile size, %s px", tile)
                    raise
                pending.appendleft(region)
                continue
            memory.after_tile()
            done += region.area
            ctx.report(done, total)

    def _upscale_region(
        self, image: Image, output: Image, region: _Region, overlap: int
    ) -> tuple[int, int]:
        """Upscale `region` into `output`; return its tile's input width and height."""
        height, width = image.shape[:2]
        scale = self._scale
        # The tile is the region plus up to `overlap` pixels of context on each side.
        px0, py0 = max(region.x0 - overlap, 0), max(region.y0 - overlap, 0)
        px1, py1 = min(region.x1 + overlap, width), min(region.y1 + overlap, height)
        tile = np.ascontiguousarray(image[py0:py1, px0:px1])
        result = self._tiles.upscale_tile(tile)
        expected = ((py1 - py0) * scale, (px1 - px0) * scale, image.shape[2])
        if result.shape != expected:
            raise ValueError(f"upscale_tile returned shape {result.shape}, expected {expected}")
        if not np.isfinite(result).all():
            raise NonFiniteOutput("a tile's output holds NaN or infinity")
        _blend_in(result, output, region, (px0, py0), scale)
        return px1 - px0, py1 - py0


def _blend_in(
    result: Image, output: Image, region: _Region, origin: tuple[int, int], scale: int
) -> None:
    """Add `region`'s share of the output, from its upscaled tile `result`, whose top-left
    corner is at the input pixel `origin` (x, y).

    A tile's weight is the product of its weights along x and y. Only the strips along the
    region's edges are weighted, so blending needs no array of the tile's or image's size.
    """
    height, width = output.shape[0] // scale, output.shape[1] // scale
    rows, y_core = _weights(region.y0, region.y1, height, scale)
    columns, x_core = _weights(region.x0, region.x1, width, scale)
    first_row, first_column = _blended_start(region.y0) * scale, _blended_start(region.x0) * scale
    top, left = first_row - origin[1] * scale, first_column - origin[0] * scale
    result = result[top : top + len(rows), left : left + len(columns)]
    output = output[first_row : first_row + len(rows), first_column : first_column + len(columns)]

    everywhere = slice(0, len(columns))
    for y, x in (
        (slice(0, y_core.start), everywhere),
        (slice(y_core.stop, len(rows)), everywhere),
        (y_core, slice(0, x_core.start)),
        (y_core, slice(x_core.stop, len(columns))),
    ):
        output[y, x] += result[y, x] * (rows[y, None] * columns[None, x])[:, :, None]
    # No other tile reaches the core.
    output[y_core, x_core] = result[y_core, x_core]


def _blended_start(start: int) -> int:
    """The first input pixel that a region starting at `start` contributes to."""
    return max(start - BLEND, 0)


def _weights(start: int, stop: int, size: int, scale: int) -> tuple[Image, slice]:
    """The weights, along one axis of an image of `size` input pixels, of a region from
    `start` to `stop`: one for each output pixel it contributes to, and the slice of them,
    maybe empty, that no other region contributes to.

    The weights rise from 0 to 1 across the region's start and fall back across its stop. As
    they depend only on where those edges are, one region's fall and the next one's rise add
    up to 1, and so do the products along x and y of every region that reaches a pixel,
    where four tiles meet, where tiles of different sizes meet, and where a tile is narrower
    than the blend.
    """
    first, last = _blended_start(start), min(stop + BLEND, size)
    positions = (np.arange(first * scale, last * scale) + 0.5) / scale
    weights = np.ones(len(positions), dtype=np.float32)
    core_start, core_stop = 0, len(weights)
    if start > 0:
        weights = _rise(positions, start)
        core_start = min((start + BLEND - first) * scale, len(weights))
    if stop < size:
        weights = weights - _rise(positions, stop)
        core_stop = max((stop - BLEND - first) * scale, core_start)
    return weights, slice(core_start, core_stop)


def _rise(positions: NDArray[np.float64], edge: int) -> Image:
    """0 up to BLEND before `edge`, 1 from BLEND after it, and linear between."""
    return np.clip((positions - (edge - BLEND)) / (2 * BLEND), 0, 1).astype(np.float32)
