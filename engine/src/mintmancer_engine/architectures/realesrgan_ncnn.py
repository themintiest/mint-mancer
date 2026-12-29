"""Real-ESRGAN's Models on ncnn, one tile at a time, on any Vulkan GPU or the CPU: RRDBNet
ones such as RealESRGAN_x4plus (Architecture `realesrgan`), and SRVGGNetCompact ones such as
realesr-general-x4v3 (Architecture `srvgg`), which are far smaller and faster.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off. An
ncnn network carries its own structure, so both Architectures run on the same code and
differ only in their memory per pixel. Their ncnn weights have the input blob `data` and the
output blob `output`, RGB in [0, 1], channels first: Real-ESRGAN's own conversion for
RRDBNet, and `scripts/srvgg_ncnn_weights.py`'s for SRVGGNetCompact.
"""

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model, NonFiniteOutput
from mintmancer_engine.architectures.ncnn_networks import NcnnNetwork

# Memory per input pixel of a tile, for RealESRGAN_x4plus. On Vulkan in FP16, a tile peaks
# at 21.2 KB per pixel, and the pools, emptied once per image, grow to about twice that
# over a whole image. On the CPU, where the pools are emptied after every tile, the Engine
# process's commit charge peaks at 52 KiB per pixel.
RRDBNET_BYTES_PER_PIXEL = {"gpu": 44 * 1024, "cpu": 52 * 1024}

# For realesr-general-x4v3. A tile peaks at 2.8 KiB per pixel on the CPU and at 1.7 KiB on
# Vulkan in FP16, there measured on a software Vulkan driver, with pools that can grow to
# twice that over an image. Rounded up generously: at these sizes a tile reaches tiled()'s
# largest size on nearly every Device anyway.
SRVGG_BYTES_PER_PIXEL = {"gpu": 6 * 1024, "cpu": 4 * 1024}

_INPUT = "data"
_OUTPUT = "output"


class RealEsrganNcnn:
    """A TileUpscaler for Real-ESRGAN's Models on ncnn."""

    def __init__(self) -> None:
        self._network: NcnnNetwork | None = None
        self._scale = 0

    def load(self, model: Model, device: DeviceFacts) -> None:
        self._network = NcnnNetwork(model, device)
        self._scale = model.native_scale

    def upscale_tile(self, tile: Image) -> Image:
        if self._network is None:
            raise RuntimeError("upscale_tile before load")
        height, width = tile.shape[:2]
        result = self._network.run(_INPUT, _OUTPUT, tile.transpose(2, 0, 1))
        expected = (3, height * self._scale, width * self._scale)
        if result.shape != expected:
            raise ValueError(f"the network returned shape {result.shape}, expected {expected}")
        if not np.isfinite(result).all():
            raise NonFiniteOutput("ncnn's output holds NaN or infinity")
        return np.ascontiguousarray(np.clip(result, 0, 1).transpose(1, 2, 0), dtype=np.float32)

    def end_image(self) -> None:
        if self._network is not None:
            self._network.end_image()
