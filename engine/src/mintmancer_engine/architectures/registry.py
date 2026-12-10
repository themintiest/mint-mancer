"""The registry: the implementation of the upscaling contract for each (Architecture, Runtime).

A Model package names its Models' Architecture and Runtime; a Model is usable only when its
pair is registered here and its Runtime is available.
"""

from mintmancer_engine.architectures.contract import UpscalerFactory
from mintmancer_engine.architectures.realesrgan_torch import BYTES_PER_PIXEL, RealEsrganTorch
from mintmancer_engine.architectures.tiled import tiled

# (Architecture, Runtime) -> a factory for its ImageUpscaler. A tile-based implementation
# is registered wrapped in tiled(); a whole-image implementation is registered as it is.
REGISTRY: dict[tuple[str, str], UpscalerFactory] = {
    ("realesrgan", "torch"): tiled(RealEsrganTorch, bytes_per_pixel=BYTES_PER_PIXEL),
}
