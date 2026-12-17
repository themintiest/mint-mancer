"""Vulkan in the Engine's own process, once the probe at startup has succeeded.

The Engine creates its own Vulkan instance the first time it needs one, which is when a Job
runs on a GPU: never before the probe has shown that creating one doesn't crash. The
instance gives each Job its snapshot of a GPU's free memory, and the order in which the
loader enumerates the physical devices, which a Runtime that numbers GPUs in that order
(ncnn) maps Device ids to. It uses the System32 loader, so it loads `vulkan-1.dll` before
any Runtime does, and the Runtime gets the same loader.
"""

import atexit
import logging
import threading

from mintmancer_engine.devices.vulkan_api import PhysicalDevice, VulkanInstance, VulkanUnavailable

logger = logging.getLogger(__name__)

_lock = threading.Lock()
_probe_succeeded = False
_instance: VulkanInstance | None = None


def allow_in_process_vulkan() -> None:
    """Record that the probe succeeded, so that the Engine may now use Vulkan itself."""
    global _probe_succeeded
    with _lock:
        _probe_succeeded = True


def vulkan_order() -> list[PhysicalDevice]:
    """Every physical device, in the loader's enumeration order, CPU-type ones included.

    Raises VulkanUnavailable when the probe didn't succeed or Vulkan fails now.
    """
    with _lock:
        return _instance_now().physical_devices()


def gpu_free_memory_bytes(uuid: str) -> int | None:
    """The free memory of the GPU with Vulkan `deviceUUID` `uuid`: `heapBudget - heapUsage`
    of its device-local heap. None when it isn't known."""
    try:
        budget = _heap_budget(uuid)
    except VulkanUnavailable:
        logger.exception("The free memory of GPU %s isn't known", uuid)
        return None
    if budget is None:
        return None
    heap_budget, heap_usage = budget
    return max(heap_budget - heap_usage, 0)


def gpu_memory_used_bytes(uuid: str) -> int | None:
    """The memory this process uses on the device-local heap of the GPU with Vulkan
    `deviceUUID` `uuid`: its `heapUsage`. None when it isn't known, as on a GPU without
    VK_EXT_memory_budget."""
    try:
        budget = _heap_budget(uuid)
    except VulkanUnavailable as error:
        logger.warning("The memory used on GPU %s isn't known: %s", uuid, error)
        return None
    return None if budget is None else budget[1]


def _heap_budget(uuid: str) -> tuple[int, int] | None:
    with _lock:
        instance = _instance_now()
        devices = instance.physical_devices()
        index = next((i for i, d in enumerate(devices) if d.uuid == uuid), None)
        return None if index is None else instance.heap_budget(index)


def _instance_now() -> VulkanInstance:
    global _instance
    if not _probe_succeeded:
        raise VulkanUnavailable("detection_failed", "the Vulkan probe didn't succeed")
    if _instance is None:
        _instance = VulkanInstance()
        atexit.register(_destroy)
        logger.info("Vulkan instance created in the Engine's process")
    return _instance


def _destroy() -> None:
    global _instance
    with _lock:
        if _instance is not None:
            _instance.destroy()
            _instance = None
