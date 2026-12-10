"""Real-ESRGAN on PyTorch: RRDBNet Models such as RealESRGAN_x4plus, one tile at a time.

It is registered wrapped in tiled(), which owns tiling and the out-of-memory back-off.
PyTorch is imported only inside `load()` and `upscale_tile()`, so the Engine starts without
it. The network's sizes are read from the Model's weights, so every RRDBNet Model of
Real-ESRGAN (x1, x2 or x4, any number of blocks) runs without code of its own.
"""

from collections.abc import Mapping
from typing import Any

import numpy as np

from mintmancer_engine.architectures.contract import DeviceFacts, Image, Model, OutOfMemory
from mintmancer_engine.architectures.rrdbnet import build_rrdbnet

# Device memory per input pixel of a tile. Measured for RealESRGAN_x4plus in float32 on
# CUDA: the peak is 17.3 KiB per pixel, whatever the tile size.
BYTES_PER_PIXEL = 18 * 1024

# Native scale -> how much RRDBNet shrinks its input with pixel-unshuffle before its x4
# trunk. The input's sides must be multiples of it.
_UNSHUFFLE = {4: 1, 2: 2, 1: 4}


class RealEsrganTorch:
    """A TileUpscaler for Real-ESRGAN's RRDBNet Models on PyTorch, on a CUDA GPU or the CPU."""

    def __init__(self) -> None:
        self._net: Any = None  # torch.nn.Module
        self._device: Any = None  # torch.device
        self._scale = 0

    def load(self, model: Model, device: DeviceFacts) -> None:
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        if model.native_scale not in _UNSHUFFLE:
            raise ValueError(f"RRDBNet Models are x1, x2 or x4, not x{model.native_scale}")
        checkpoint = torch.load(model.weights, map_location="cpu", weights_only=True)
        weights = _network_weights(checkpoint)
        net = build_rrdbnet(scale=model.native_scale, **_network_sizes(weights, model.native_scale))
        net.load_state_dict(weights, strict=True)
        # The Device's id is "cpu" or "cuda:<index>", which PyTorch reads as it is.
        target = torch.device(device.id)
        try:
            self._net = net.eval().requires_grad_(False).to(target)
        except torch.cuda.OutOfMemoryError as error:
            raise OutOfMemory from error
        self._device = target
        self._scale = model.native_scale

    def upscale_tile(self, tile: Image) -> Image:
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        try:
            return self._upscale(tile)
        except torch.cuda.OutOfMemoryError as error:
            raise OutOfMemory from error
        finally:
            if self._device.type == "cuda":
                # PyTorch keeps the memory a tile used for the next one. Give it back, so
                # that other programs can use it once the Job is done, and the next Job's
                # snapshot of free memory doesn't count it as used. It costs a few
                # milliseconds per tile.
                torch.cuda.empty_cache()

    def _upscale(self, tile: Image) -> Image:
        import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

        height, width = tile.shape[:2]
        scale = self._scale
        multiple = _UNSHUFFLE[scale]
        with torch.inference_mode():
            x = torch.from_numpy(tile).permute(2, 0, 1).unsqueeze(0).to(self._device)
            # Pad the bottom and right edges to a multiple of the unshuffle factor; the
            # padding is cropped off the result.
            pad_h, pad_w = -height % multiple, -width % multiple
            if pad_h or pad_w:
                x = torch.nn.functional.pad(x, (0, pad_w, 0, pad_h), mode="replicate")
            y = self._net(x)[:, :, : height * scale, : width * scale].clamp_(0, 1)
            result = y.squeeze(0).permute(1, 2, 0).cpu().numpy()
        return np.ascontiguousarray(result, dtype=np.float32)


def _network_weights(checkpoint: Mapping[str, Any]) -> Mapping[str, Any]:
    """The network's weights in a BasicSR checkpoint: `params_ema` when there is one, as
    Real-ESRGAN prefers, else `params`, else the checkpoint itself."""
    for key in ("params_ema", "params"):
        if key in checkpoint:
            return checkpoint[key]
    return checkpoint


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
