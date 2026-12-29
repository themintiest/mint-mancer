"""Real-ESRGAN's SRVGGNetCompact checkpoints as ncnn weights.

Real-ESRGAN publishes no ncnn weights for realesr-general-x4v3, so build_model_packages.py
makes them from its PyTorch checkpoint with this module. The network is a plain chain of
convolutions and PReLUs, then a pixel shuffle, added to the input enlarged by nearest
neighbour, so its ncnn form is written out here rather than traced by a converter.

The checkpoint is a zip whose tensors are raw little-endian FP32 files, numbered in the
order of the network's layers. They are read as such: nothing is unpickled, and PyTorch
isn't needed. The caller checks the checkpoint and the results against pinned SHA-256
checksums, which is what makes relying on that order safe.
"""

import math
import struct
import zipfile
from pathlib import Path

_NCNN_MAGIC = 7767517
# The flag before a convolution's weights in a `.bin` that says they are plain FP32.
_FP32 = struct.pack("<I", 0)


def convert(
    checkpoint: Path, *, convolutions: int = 34, features: int = 64, scale: int = 4
) -> tuple[bytes, bytes]:
    """The `.param` and the `.bin` of the network in `checkpoint`, with `convolutions`
    convolutions in all. Its input blob is `data` and its output blob `output`, RGB in
    [0, 1], channels first, as in Real-ESRGAN's own ncnn weights."""
    layers = [
        "Input data 0 1 data",
        "Split split 1 2 data chain base",
    ]
    weights = bytearray()
    blob = "chain"
    with zipfile.ZipFile(checkpoint) as archive:
        tensors = iter(range(3 * convolutions - 1))

        def tensor(*shape: int) -> bytes:
            data = archive.read(f"archive/data/{next(tensors)}")
            if len(data) != 4 * math.prod(shape):
                raise ValueError(f"{checkpoint.name} isn't the expected SRVGGNetCompact")
            return data

        for index in range(convolutions):
            last = index == convolutions - 1
            inputs = 3 if index == 0 else features
            outputs = 3 * scale**2 if last else features
            size = outputs * inputs * 3 * 3
            # 0: outputs, 1: kernel, 4: padding, 5: has a bias, 6: number of weights.
            layers.append(
                f"Convolution conv{index} 1 1 {blob} conv{index} 0={outputs} 1=3 4=1 5=1 6={size}"
            )
            weights += _FP32 + tensor(outputs, inputs, 3, 3) + tensor(outputs)
            blob = f"conv{index}"
            if not last:
                layers.append(f"PReLU prelu{index} 1 1 {blob} prelu{index} 0={features}")
                weights += tensor(features)
                blob = f"prelu{index}"
    layers += [
        f"PixelShuffle shuffle 1 1 {blob} residual 0={scale}",
        f"Interp nearest 1 1 base enlarged 0=1 1={scale}.0 2={scale}.0",
        "BinaryOp add 2 1 residual enlarged output 0=0",
    ]
    # One blob for each layer's output, and one more for the split's second.
    lines = [str(_NCNN_MAGIC), f"{len(layers)} {len(layers) + 1}", *layers]
    return ("\n".join(lines) + "\n").encode("ascii"), bytes(weights)
