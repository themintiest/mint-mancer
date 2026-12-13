"""What the tile-based implementations on PyTorch share: reading a network's weights, putting
the network on its Device, and running a tile there.

PyTorch is imported only inside these functions, so the Engine starts without it.
"""

from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from typing import Any

from mintmancer_engine.architectures.contract import Model, OutOfMemory


def read_network_weights(model: Model) -> Mapping[str, Any]:
    """The network's weights in the Model's one checkpoint file, loaded with
    `weights_only=True`, so nothing in it is unpickled. In a BasicSR checkpoint they are
    `params_ema` when there is one, as Real-ESRGAN prefers, else `params`; any other
    checkpoint is the weights themselves."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    if len(model.weights) != 1:
        raise ValueError(f"a PyTorch Model has one weights file, not {len(model.weights)}")
    checkpoint = torch.load(model.weights[0].path, map_location="cpu", weights_only=True)
    for key in ("params_ema", "params"):
        if key in checkpoint:
            return checkpoint[key]
    return checkpoint


def place_network(net: Any, device_id: str) -> tuple[Any, Any]:  # noqa: ANN401  # torch types
    """`net`, ready for inference on the Device `device_id`, and that Device as a
    `torch.device`. Raises OutOfMemory when the network doesn't fit."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    target = torch.device(device_id) if device_id == "cpu" else cuda_device(device_id)
    try:
        return net.eval().requires_grad_(False).to(target), target
    except torch.cuda.OutOfMemoryError as error:
        raise OutOfMemory from error


def cuda_device(device_id: str) -> Any:  # noqa: ANN401  # a torch.device
    """The CUDA device of the GPU whose Vulkan `deviceUUID` is `device_id`: for an NVIDIA GPU,
    the same UUID that CUDA reports. Raises LookupError when CUDA has no such GPU."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    for index in range(torch.cuda.device_count()):
        if str(torch.cuda.get_device_properties(index).uuid) == device_id:
            return torch.device("cuda", index)
    raise LookupError(f"CUDA has no GPU {device_id}")


@contextmanager
def running_tile(device: Any) -> Iterator[None]:  # noqa: ANN401  # a torch.device
    """Run one tile on `device`: PyTorch's out-of-memory error becomes OutOfMemory, and the
    memory the tile used is given back afterwards."""
    import torch  # pyright: ignore[reportMissingImports]  # PyTorch is optional; CI has none

    try:
        yield
    except torch.cuda.OutOfMemoryError as error:
        raise OutOfMemory from error
    finally:
        if device.type == "cuda":
            # PyTorch keeps the memory a tile used for the next one. Give it back, so that
            # other programs can use it once the Job is done, and the next Job's snapshot
            # of free memory doesn't count it as used. It costs a few milliseconds per tile.
            torch.cuda.empty_cache()
