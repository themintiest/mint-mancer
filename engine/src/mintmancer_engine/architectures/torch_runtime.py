"""PyTorch's Runtime check: it is available when `torch` imports, and it can use the CPU and
the NVIDIA GPUs whose driver is recent enough for its CUDA build."""

import importlib
import logging
from collections.abc import Sequence

from mintmancer_engine.architectures.runtime_report import RuntimeReport
from mintmancer_engine.devices import GPU, NVIDIA, Device, DeviceReason

logger = logging.getLogger(__name__)

# The oldest Windows driver that supports CUDA 12.8 (GA), the CUDA version of the PyTorch
# build MintMancer uses. Older drivers can't run that build.
MIN_DRIVER_VERSION = "570.65"


def torch_check(devices: Sequence[Device]) -> RuntimeReport:
    """Whether PyTorch works, and the Devices it can't use."""
    try:
        torch = importlib.import_module("torch")
    except Exception:  # A broken install fails in many ways: ImportError, OSError for DLLs, ...
        logger.warning("PyTorch is unavailable: torch doesn't import", exc_info=True)
        return RuntimeReport(available=False)
    logger.info("PyTorch %s is available", getattr(torch, "__version__", "?"))
    has_cuda = getattr(getattr(torch, "version", None), "cuda", None) is not None
    refused = {
        device.id: reason
        for device in devices
        if device.kind == GPU and (reason := _refusal(device, has_cuda)) is not None
    }
    return RuntimeReport(available=True, refused=refused)


def _refusal(gpu: Device, has_cuda: bool) -> DeviceReason | None:
    if not has_cuda or gpu.vendor_id != NVIDIA or gpu.driver_version is None:
        return DeviceReason("no_cuda")
    if _version_key(gpu.driver_version) < _version_key(MIN_DRIVER_VERSION):
        return DeviceReason(
            "driver_too_old", {"found": gpu.driver_version, "required": MIN_DRIVER_VERSION}
        )
    return None


def _version_key(version: str) -> tuple[int, ...]:
    try:
        return tuple(int(part) for part in version.split("."))
    except ValueError:
        return ()
