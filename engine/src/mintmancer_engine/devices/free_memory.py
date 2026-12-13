"""A snapshot of a Device's free memory, taken before each Job to size its work.

For a GPU, `heapBudget - heapUsage` of its device-local heap, from the Engine's own Vulkan
instance. On Windows the NVIDIA driver's budget leaves out what other processes use, so for
an NVIDIA GPU the snapshot is the smaller of that and the free memory nvidia-smi reports, or
Vulkan's figure alone when nvidia-smi has none. For the CPU, the physical memory Windows
reports as available.
"""

import ctypes
import logging
from ctypes import Structure, c_uint32, c_uint64

from mintmancer_engine.devices.detection import CPU, NVIDIA, Device, nvidia_free_memory_bytes
from mintmancer_engine.devices.vulkan_devices import gpu_free_memory_bytes

logger = logging.getLogger(__name__)


class _MemoryStatusEx(Structure):
    _fields_ = [
        ("dwLength", c_uint32),
        ("dwMemoryLoad", c_uint32),
        ("ullTotalPhys", c_uint64),
        ("ullAvailPhys", c_uint64),
        ("ullTotalPageFile", c_uint64),
        ("ullAvailPageFile", c_uint64),
        ("ullTotalVirtual", c_uint64),
        ("ullAvailVirtual", c_uint64),
        ("ullAvailExtendedVirtual", c_uint64),
    ]


def free_memory_bytes(device: Device) -> int | None:
    """The free memory of `device` now, or None when it isn't known."""
    if device.kind == CPU:
        return _available_ram()
    figures = [gpu_free_memory_bytes(device.id)]
    if device.vendor_id == NVIDIA:
        figures.append(nvidia_free_memory_bytes(device.id))
    known = [figure for figure in figures if figure is not None]
    return min(known) if known else None


def _available_ram() -> int | None:
    status = _MemoryStatusEx(dwLength=ctypes.sizeof(_MemoryStatusEx))
    if not ctypes.windll.kernel32.GlobalMemoryStatusEx(ctypes.byref(status)):
        logger.warning("The available memory isn't known: GlobalMemoryStatusEx failed")
        return None
    return status.ullAvailPhys
