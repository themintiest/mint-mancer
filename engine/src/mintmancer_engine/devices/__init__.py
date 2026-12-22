"""Device detection, with no Runtime installed: hardware facts, free-memory snapshots, and
readings of the memory the Engine itself uses. Also what the Engine sets up in Windows for its
own process at startup: its DLL search, and its child processes ending with it."""

from mintmancer_engine.devices.child_processes import end_child_processes_with_engine
from mintmancer_engine.devices.detection import (
    CPU,
    GPU,
    NVIDIA,
    Device,
    DeviceReason,
    detect_devices,
)
from mintmancer_engine.devices.dll_search import limit_dll_search
from mintmancer_engine.devices.free_memory import free_memory_bytes
from mintmancer_engine.devices.process_commit import Commit, process_commit
from mintmancer_engine.devices.vulkan_api import PhysicalDevice, VulkanUnavailable
from mintmancer_engine.devices.vulkan_devices import gpu_memory_used_bytes, vulkan_order

__all__ = [
    "CPU",
    "Commit",
    "GPU",
    "NVIDIA",
    "Device",
    "DeviceReason",
    "PhysicalDevice",
    "VulkanUnavailable",
    "detect_devices",
    "end_child_processes_with_engine",
    "free_memory_bytes",
    "gpu_memory_used_bytes",
    "limit_dll_search",
    "process_commit",
    "vulkan_order",
]
