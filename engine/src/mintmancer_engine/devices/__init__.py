"""Device detection, with no Runtime installed: hardware facts, and free-memory snapshots."""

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
from mintmancer_engine.devices.vulkan_api import PhysicalDevice, VulkanUnavailable
from mintmancer_engine.devices.vulkan_devices import vulkan_order

__all__ = [
    "CPU",
    "GPU",
    "NVIDIA",
    "Device",
    "DeviceReason",
    "PhysicalDevice",
    "VulkanUnavailable",
    "detect_devices",
    "free_memory_bytes",
    "limit_dll_search",
    "vulkan_order",
]
