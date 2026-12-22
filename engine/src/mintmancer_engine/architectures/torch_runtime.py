"""PyTorch's Runtime check: it is available when `torch` imports, and it can use the CPU and
the NVIDIA GPUs whose driver is recent enough for its CUDA build. A GPU without fast FP16 is
one it is slow on."""

import importlib
import logging
from collections.abc import Sequence
from typing import Any

from mintmancer_engine.architectures.runtime_report import RuntimeReport
from mintmancer_engine.architectures.torch_networks import has_fast_fp16
from mintmancer_engine.devices import GPU, NVIDIA, Device, DeviceReason

logger = logging.getLogger(__name__)

# The oldest Windows driver that supports CUDA 12.8 (GA), the CUDA version of the PyTorch
# build MintMancer uses. Older drivers can't run that build.
MIN_DRIVER_VERSION = "570.65"


def torch_check(devices: Sequence[Device]) -> RuntimeReport:
    """Whether PyTorch works, the Devices it can't use, and the GPUs it is slow on."""
    try:
        torch = importlib.import_module("torch")
    except Exception:  # A broken install fails in many ways: ImportError, OSError for DLLs, ...
        logger.warning("PyTorch is unavailable: torch doesn't import", exc_info=True)
        return RuntimeReport(available=False)
    logger.info("PyTorch %s is available", getattr(torch, "__version__", "?"))
    has_cuda = getattr(getattr(torch, "version", None), "cuda", None) is not None
    gpus = [device for device in devices if device.kind == GPU]
    refused = {gpu.id: reason for gpu in gpus if (reason := _driver_refusal(gpu, has_cuda))}
    slow: frozenset[str] = frozenset()
    if any(gpu.id not in refused for gpu in gpus):
        runnable = _cuda_runnable_uuids(torch)
        for gpu in gpus:
            if gpu.id not in refused and gpu.id not in runnable:
                refused[gpu.id] = DeviceReason("no_cuda")
        slow = frozenset(
            gpu.id for gpu in gpus if gpu.id not in refused and not has_fast_fp16(gpu.id)
        )
    return RuntimeReport(available=True, refused=refused, slow=slow)


def _driver_refusal(gpu: Device, has_cuda: bool) -> DeviceReason | None:
    """Why PyTorch's CUDA build can't use `gpu`, from its vendor and NVIDIA driver alone.
    When the driver's version is unknown (nvidia-smi missing or failing), CUDA decides."""
    if not has_cuda or gpu.vendor_id != NVIDIA:
        return DeviceReason("no_cuda")
    if gpu.driver_version is None:
        return None
    if _version_key(gpu.driver_version) < _version_key(MIN_DRIVER_VERSION):
        return DeviceReason(
            "driver_too_old", {"found": gpu.driver_version, "required": MIN_DRIVER_VERSION}
        )
    return None


def _cuda_runnable_uuids(torch: Any) -> set[str]:  # noqa: ANN401  # the torch module
    """The UUIDs of the GPUs that CUDA sees and that PyTorch's build has code for. A GPU can
    be hidden from CUDA (CUDA_VISIBLE_DEVICES), or newer or older than the build supports."""
    try:
        architectures = set(torch.cuda.get_arch_list())
        runnable = set()
        for index in range(torch.cuda.device_count()):
            properties = torch.cuda.get_device_properties(index)
            if _has_code_for(architectures, properties.major, properties.minor):
                runnable.add(str(properties.uuid))
            else:
                logger.warning(
                    "PyTorch has no code for %s (sm_%s%s)",
                    properties.name,
                    properties.major,
                    properties.minor,
                )
    except Exception:  # CUDA fails to start in many ways; then no GPU is runnable
        logger.warning("CUDA doesn't start", exc_info=True)
        return set()
    return runnable


def _has_code_for(architectures: set[str], major: int, minor: int) -> bool:
    """Whether a build for `architectures` (`sm_86`, `compute_90`, ...) runs on compute
    capability major.minor: machine code for the same major version and an equal or lower
    minor one, or PTX for an equal or lower capability, which the driver compiles."""
    for arch in architectures:
        kind, _, number = arch.partition("_")
        if not number.isdigit():
            continue
        arch_major, arch_minor = divmod(int(number), 10)
        if kind == "sm" and arch_major == major and arch_minor <= minor:
            return True
        if kind == "compute" and (arch_major, arch_minor) <= (major, minor):
            return True
    return False


def _version_key(version: str) -> tuple[int, ...]:
    try:
        return tuple(int(part) for part in version.split("."))
    except ValueError:
        return ()
