"""Real-ESRGAN on ncnn: RRDBNet Models such as RealESRGAN_x4plus, one tile at a time, on any
Vulkan GPU or the CPU.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off. The
Model's ncnn weights are Real-ESRGAN's own conversion: input blob `data` and output blob
`output`, RGB in [0, 1], channels first.
"""

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model, NonFiniteOutput
from mintmancer_engine.architectures.ncnn_networks import NcnnNetwork

# Memory per input pixel of a tile, for RealESRGAN_x4plus. On Vulkan in FP16, a tile peaks
# at 21.2 KB per pixel, and the pools, emptied once per image, grow to about twice that
# over a whole image. On the CPU, where the pools are emptied after every tile, the Engine
# process's commit charge peaks at 52 KiB per pixel.
BYTES_PER_PIXEL = {"gpu": 44 * 1024, "cpu": 52 * 1024}

_INPUT = "data"
_OUTPUT = "output"


class RealEsrganNcnn:
    """A TileUpscaler for Real-ESRGAN's RRDBNet Models on ncnn."""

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
