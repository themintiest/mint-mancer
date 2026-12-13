"""ncnn's Runtime check: it is available when `ncnn` imports, and it can use the CPU and every
Vulkan GPU on which it would compute in FP16.

ncnn's FP32 path on Vulkan gave wrong output for some tile shapes, so a GPU on which ncnn
would have neither FP16 storage nor FP16 arithmetic is refused rather than run in FP32.
ncnn's Python API doesn't say what it decides for a GPU, so the check applies ncnn's own
rule (`src/gpu.cpp`, 1.0.20261020) to the features the Vulkan probe reported. ncnn also
reports FP16 packing on every GPU, which doesn't count here: it alone leaves the arithmetic
and storage in FP32.
"""

import importlib
import logging
from collections.abc import Sequence

from mintmancer_engine.architectures.runtime_report import RuntimeReport
from mintmancer_engine.devices import GPU, Device, DeviceReason

logger = logging.getLogger(__name__)

_ARM = 0x13B5
_QUALCOMM = 0x5143
_VIVANTE = 0x10002
# ARM Mali and Qualcomm Adreno GPUs whose drivers accept FP16 arithmetic without reporting
# it: ncnn turns it on for them.
_IMPLICIT_FP16_ARITHMETIC = {
    _ARM: {
        0x7500001,
        0x7501000,
        0x8602000,
        0x8800020,
        0x70930000,
        0x70901010,
        0x72120000,
        0x74021000,
        0x60A00002,
        0x62210001,
    },
    _QUALCOMM: {0x6030001, 0x6040001, 0x6050002},
}


def ncnn_check(devices: Sequence[Device]) -> RuntimeReport:
    """Whether ncnn works, and the Devices it can't use."""
    try:
        ncnn = importlib.import_module("ncnn")
    except Exception:  # A broken install fails in many ways: ImportError, OSError for DLLs, ...
        logger.warning("ncnn is unavailable: ncnn doesn't import", exc_info=True)
        return RuntimeReport(available=False)
    logger.info("ncnn %s is available", getattr(ncnn, "__version__", "?"))
    refused = {
        device.id: DeviceReason("no_fp16")
        for device in devices
        if device.kind == GPU and not has_fp16(device)
    }
    return RuntimeReport(available=True, refused=refused)


def has_fp16(gpu: Device) -> bool:
    """Whether ncnn would have FP16 storage or FP16 arithmetic on `gpu`, adjusting the
    features the probe reported for the driver bugs ncnn knows."""
    vendor, device, api = gpu.vendor_id, gpu.device_id, gpu.vulkan_api_version or 0
    storage, arithmetic = gpu.fp16_storage, gpu.fp16_arithmetic
    if vendor == _ARM and api < _version(1, 0, 82):
        storage = False  # Mali's 16-bit storage is broken on old drivers.
    if vendor == _VIVANTE and device == 0x70006214 and api == _version(1, 1, 82):
        storage = False  # So is the Vivante GC1700's.
    if device in _IMPLICIT_FP16_ARITHMETIC.get(vendor or 0, set()):
        arithmetic = True
    if vendor == _QUALCOMM and not storage:
        arithmetic = False  # FP16 arithmetic is wrong on old Adreno drivers.
    return storage or arithmetic


def _version(major: int, minor: int, patch: int) -> int:
    """VK_MAKE_VERSION."""
    return (major << 22) | (minor << 12) | patch
