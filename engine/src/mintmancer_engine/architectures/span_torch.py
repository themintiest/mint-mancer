"""SPAN on PyTorch: SPAN Models such as 4xNomos8k_span_otf_medium, one tile at a time.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off.
PyTorch is imported only inside functions, so the Engine starts without it. The network's
sizes are read from the Model's weights, so every SPAN Model (any scale, input and output
channels, and feature width) runs without code of its own.
"""

from collections.abc import Mapping
from typing import Any

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model
from mintmancer_engine.architectures.span import build_span
from mintmancer_engine.architectures.torch_networks import (
    place_network,
    read_network_weights,
    running_tile,
)

# Device memory per input pixel of a tile. Measured for 4xNomos8k_span_otf_medium in float32
# on CUDA by tests/test_span.py: about 4.05 KiB per pixel, whatever the tile size, counting
# what PyTorch's allocator reserves. Rounded up, so that the first tile fits.
BYTES_PER_PIXEL = int(4.25 * 1024)


class SpanTorch:
    """A TileUpscaler for SPAN Models on PyTorch, on a CUDA GPU or the CPU."""

    def __init__(self) -> None:
        self._net: Any = None  # torch.nn.Module
        self._device: Any = None  # torch.device

    def load(self, model: Model, device: DeviceFacts) -> None:
        weights = read_network_weights(model)
        num_in_ch, num_out_ch, feature_channels = _network_sizes(weights, model.native_scale)
        net = build_span(num_in_ch, num_out_ch, feature_channels, upscale=model.native_scale)
        net.load_state_dict(weights, strict=True)
        net.fuse()
        self._net, self._device = place_network(net, device.id)

    def end_image(self) -> None:
        """PyTorch gives back each tile's memory after the tile."""

    def upscale_tile(self, tile: Image) -> Image:
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        with running_tile(self._device), torch.inference_mode():
            x = torch.from_numpy(tile).permute(2, 0, 1).unsqueeze(0).to(self._device)
            y = self._net(x).clamp_(0, 1)
            result = y.squeeze(0).permute(1, 2, 0).cpu().numpy()
        return np.ascontiguousarray(result, dtype=np.float32)


def _network_sizes(weights: Mapping[str, Any], scale: int) -> tuple[int, int, int]:
    """SPAN's input channels, output channels and features, read from the shapes of its
    weights."""
    first = weights["conv_1.sk.weight"]  # features x input channels x 1 x 1
    upsampled = weights["upsampler.0.weight"].shape[0]  # output channels x scale squared
    if upsampled % scale**2:
        raise ValueError(f"This SPAN Model's upsampler doesn't fit x{scale}")
    return first.shape[1], upsampled // scale**2, first.shape[0]
