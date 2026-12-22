"""Real-ESRGAN on PyTorch: RRDBNet Models such as RealESRGAN_x4plus, one tile at a time.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off.
PyTorch is imported only inside functions, so the Engine starts without it. The network's
sizes are read from the Model's weights, so every RRDBNet Model of Real-ESRGAN (x1, x2 or
x4, any number of blocks) runs without code of its own.
"""

from collections.abc import Mapping
from typing import Any

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model
from mintmancer_engine.architectures.rrdbnet import build_rrdbnet
from mintmancer_engine.architectures.torch_networks import (
    TorchBytesPerPixel,
    TorchNetwork,
    read_network_weights,
)

# Device memory per input pixel of a tile, for RealESRGAN_x4plus. On CUDA, counting what
# PyTorch's allocator reserves, a tile peaks at 7.3 KiB per pixel in FP16 and 22.9 KiB in FP32.
# Rounded up, so that the first tile fits.
BYTES_PER_PIXEL = TorchBytesPerPixel(gpu_fp16=8 * 1024, gpu_fp32=24 * 1024, cpu=18 * 1024)

# Native scale -> how much RRDBNet shrinks its input with pixel-unshuffle before its x4
# trunk. The input's sides must be multiples of it.
_UNSHUFFLE = {4: 1, 2: 2, 1: 4}


class RealEsrganTorch:
    """A TileUpscaler for Real-ESRGAN's RRDBNet Models on PyTorch, on a CUDA GPU or the CPU."""

    def __init__(self) -> None:
        self._network: TorchNetwork | None = None
        self._scale = 0

    def load(self, model: Model, device: DeviceFacts) -> None:
        if model.native_scale not in _UNSHUFFLE:
            raise ValueError(f"RRDBNet Models are x1, x2 or x4, not x{model.native_scale}")
        weights = read_network_weights(model)
        net = build_rrdbnet(scale=model.native_scale, **_network_sizes(weights, model.native_scale))
        net.load_state_dict(weights, strict=True)
        self._network = TorchNetwork(net, device, BYTES_PER_PIXEL)
        self._scale = model.native_scale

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
        height, width = tile.shape[:2]
        multiple = _UNSHUFFLE[self._scale]
        # Pad the bottom and right edges to a multiple of the unshuffle factor; the padding
        # is cropped off the result.
        pad_h, pad_w = -height % multiple, -width % multiple
        if pad_h or pad_w:
            tile = np.pad(tile, ((0, pad_h), (0, pad_w), (0, 0)), mode="edge")
        result = self._network.run(tile)[: height * self._scale, : width * self._scale]
        return np.ascontiguousarray(result)


def _network_sizes(weights: Mapping[str, Any], scale: int) -> dict[str, int]:
    """RRDBNet's sizes, read from the shapes of its weights."""
    first = weights["conv_first.weight"]  # features x input channels x 3 x 3
    return {
        "num_in_ch": first.shape[1] // _UNSHUFFLE[scale] ** 2,
        "num_out_ch": weights["conv_last.weight"].shape[0],
        "num_feat": first.shape[0],
        "num_block": len({key.split(".")[1] for key in weights if key.startswith("body.")}),
        "num_grow_ch": weights["body.0.rdb1.conv1.weight"].shape[0],
    }
