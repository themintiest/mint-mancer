"""The registry: the implementation of the upscaling contract for each (Architecture, Runtime).

A Model package names its Models' Architecture and Runtime; a Model is usable only when its
pair is registered here and its Runtime is available.
"""

from mintmancer_engine.architectures.contract import UpscalerFactory
from mintmancer_engine.architectures.realesrgan_ncnn import BYTES_PER_PIXEL as REALESRGAN_NCNN_BPP
from mintmancer_engine.architectures.realesrgan_ncnn import RealEsrganNcnn
from mintmancer_engine.architectures.realesrgan_torch import BYTES_PER_PIXEL as REALESRGAN_BPP
from mintmancer_engine.architectures.realesrgan_torch import RealEsrganTorch
from mintmancer_engine.architectures.span_torch import BYTES_PER_PIXEL as SPAN_BPP
from mintmancer_engine.architectures.span_torch import SpanTorch
from mintmancer_engine.architectures.tiled import tiled

# (Architecture, Runtime) -> a factory for its ImageUpscaler. A tile-based implementation
# is registered wrapped in tiled(); a whole-image implementation is registered as it is.
REGISTRY: dict[tuple[str, str], UpscalerFactory] = {
    ("realesrgan", "torch"): tiled(RealEsrganTorch, bytes_per_pixel=REALESRGAN_BPP),
    ("realesrgan", "ncnn"): tiled(RealEsrganNcnn, bytes_per_pixel=REALESRGAN_NCNN_BPP, vulkan=True),
    ("span", "torch"): tiled(SpanTorch, bytes_per_pixel=SPAN_BPP),
}
