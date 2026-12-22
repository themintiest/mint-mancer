"""SPAN on PyTorch: SPAN Models such as 4xNomos8k_span_otf_medium, one tile at a time.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off.
PyTorch is imported only inside functions, so the Engine starts without it. The network's
sizes are read from the Model's weights, so every SPAN Model (any scale, input and output
channels, and feature width) runs without code of its own.
"""

from collections.abc import Mapping
from typing import Any

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model
from mintmancer_engine.architectures.span import build_span
from mintmancer_engine.architectures.torch_networks import (
    TorchBytesPerPixel,
    TorchNetwork,
    read_network_weights,
)

# Device memory per input pixel of a tile, for 4xNomos8k_span_otf_medium. On CUDA, counting
# what PyTorch's allocator reserves, a tile peaks at 2.1 KiB per pixel in FP16 and 4.1 KiB in
# FP32. Rounded up, so that the first tile fits.
BYTES_PER_PIXEL = TorchBytesPerPixel(
    gpu_fp16=int(2.25 * 1024), gpu_fp32=int(4.25 * 1024), cpu=int(4.25 * 1024)
)


class SpanTorch:
    """A TileUpscaler for SPAN Models on PyTorch, on a CUDA GPU or the CPU."""

    def __init__(self) -> None:
        self._network: TorchNetwork | None = None

    def load(self, model: Model, device: DeviceFacts) -> None:
        weights = read_network_weights(model)
        num_in_ch, num_out_ch, feature_channels = _network_sizes(weights, model.native_scale)
        net = build_span(num_in_ch, num_out_ch, feature_channels, upscale=model.native_scale)
        net.load_state_dict(weights, strict=True)
        net.fuse()
        self._network = TorchNetwork(net, device, BYTES_PER_PIXEL)

    def bytes_per_pixel(self) -> int:
        """What a tile takes per input pixel, in the precision the network runs in now."""
        if self._network is None:
            raise RuntimeError("bytes_per_pixel before load")
        return self._network.bytes_per_pixel

    def end_image(self) -> None:
        """PyTorch gives back each tile's memory after the tile."""

    def upscale_tile(self, tile: Image) -> Image:
        if self._network is None:
            raise RuntimeError("upscale_tile before load")
        return self._network.run(tile)


def _network_sizes(weights: Mapping[str, Any], scale: int) -> tuple[int, int, int]:
    """SPAN's input channels, output channels and features, read from the shapes of its
    weights."""
    first = weights["conv_1.sk.weight"]  # features x input channels x 1 x 1
    upsampled = weights["upsampler.0.weight"].shape[0]  # output channels x scale squared
    if upsampled % scale**2:
        raise ValueError(f"This SPAN Model's upsampler doesn't fit x{scale}")
    return first.shape[1], upsampled // scale**2, first.shape[0]
