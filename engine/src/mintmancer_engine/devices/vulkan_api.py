"""The few Vulkan calls the Engine makes itself, through `ctypes` on the Vulkan loader.

The loader is always `vulkan-1.dll` in the System32 folder, loaded by its full path, so no
other copy is ever loaded from the working folder or PATH. Windows hands a DLL that is
already loaded to a later load of the same name, so the Engine and a Runtime that loads
`vulkan-1.dll` itself (ncnn) share this one loader.

Only what the Engine needs is declared: creating an instance, and each physical device's
identity, FP16 features and device-local memory.
"""

import ctypes
import os
from ctypes import (
    POINTER,
    Structure,
    byref,
    c_char,
    c_char_p,
    c_int32,
    c_uint8,
    c_uint32,
    c_uint64,
    c_void_p,
)
from dataclasses import dataclass
from pathlib import Path

VK_SUCCESS = 0
VK_INCOMPLETE = 5
VK_ERROR_INCOMPATIBLE_DRIVER = -9
VK_API_VERSION_1_1 = (1 << 22) | (1 << 12)

_STRUCTURE_TYPE_APPLICATION_INFO = 0
_STRUCTURE_TYPE_INSTANCE_CREATE_INFO = 1
_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2 = 1000059000
_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2 = 1000059001
_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2 = 1000059006
_STRUCTURE_TYPE_PHYSICAL_DEVICE_ID_PROPERTIES = 1000071004
_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES = 1000082000
_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES = 1000083000
_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_BUDGET_PROPERTIES = 1000237000

_MEMORY_HEAP_DEVICE_LOCAL_BIT = 0x1
_MAX_MEMORY_HEAPS = 16

# VkPhysicalDeviceType
DEVICE_TYPES = {0: "other", 1: "integrated", 2: "discrete", 3: "virtual", 4: "cpu"}


class VulkanUnavailable(Exception):
    """Vulkan can't be used: the loader doesn't load, or it makes no instance."""

    def __init__(self, code: str, detail: str) -> None:
        super().__init__(detail)
        self.code = code


class _ApplicationInfo(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("pApplicationName", c_char_p),
        ("applicationVersion", c_uint32),
        ("pEngineName", c_char_p),
        ("engineVersion", c_uint32),
        ("apiVersion", c_uint32),
    ]


class _InstanceCreateInfo(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("flags", c_uint32),
        ("pApplicationInfo", POINTER(_ApplicationInfo)),
        ("enabledLayerCount", c_uint32),
        ("ppEnabledLayerNames", c_void_p),
        ("enabledExtensionCount", c_uint32),
        ("ppEnabledExtensionNames", c_void_p),
    ]


class _PhysicalDeviceIdProperties(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("deviceUUID", c_uint8 * 16),
        ("driverUUID", c_uint8 * 16),
        ("deviceLUID", c_uint8 * 8),
        ("deviceNodeMask", c_uint32),
        ("deviceLUIDValid", c_uint32),
    ]


class _PhysicalDeviceProperties(Structure):
    # The start of VkPhysicalDeviceProperties; its limits and sparse properties follow, and
    # `_rest` leaves more than enough room for them (824 bytes in all on 64-bit Windows).
    _fields_ = [
        ("apiVersion", c_uint32),
        ("driverVersion", c_uint32),
        ("vendorID", c_uint32),
        ("deviceID", c_uint32),
        ("deviceType", c_uint32),
        ("deviceName", c_char * 256),
        ("pipelineCacheUUID", c_uint8 * 16),
        ("_rest", c_uint8 * 1024),
    ]


class _PhysicalDeviceProperties2(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("properties", _PhysicalDeviceProperties),
    ]


class _PhysicalDevice16BitStorageFeatures(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("storageBuffer16BitAccess", c_uint32),
        ("uniformAndStorageBuffer16BitAccess", c_uint32),
        ("storagePushConstant16", c_uint32),
        ("storageInputOutput16", c_uint32),
    ]


class _PhysicalDeviceShaderFloat16Int8Features(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("shaderFloat16", c_uint32),
        ("shaderInt8", c_uint32),
    ]


class _PhysicalDeviceFeatures2(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        # VkPhysicalDeviceFeatures: 55 VkBool32s.
        ("features", c_uint32 * 55),
    ]


class _MemoryType(Structure):
    _fields_ = [("propertyFlags", c_uint32), ("heapIndex", c_uint32)]


class _MemoryHeap(Structure):
    _fields_ = [("size", c_uint64), ("flags", c_uint32)]


class _PhysicalDeviceMemoryProperties(Structure):
    _fields_ = [
        ("memoryTypeCount", c_uint32),
        ("memoryTypes", _MemoryType * 32),
        ("memoryHeapCount", c_uint32),
        ("memoryHeaps", _MemoryHeap * _MAX_MEMORY_HEAPS),
    ]


class _PhysicalDeviceMemoryProperties2(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("memoryProperties", _PhysicalDeviceMemoryProperties),
    ]


class _PhysicalDeviceMemoryBudgetProperties(Structure):
    _fields_ = [
        ("sType", c_uint32),
        ("pNext", c_void_p),
        ("heapBudget", c_uint64 * _MAX_MEMORY_HEAPS),
        ("heapUsage", c_uint64 * _MAX_MEMORY_HEAPS),
    ]


class _ExtensionProperties(Structure):
    _fields_ = [("extensionName", c_char * 256), ("specVersion", c_uint32)]


@dataclass(frozen=True)
class PhysicalDevice:
    """One Vulkan physical device, as the loader enumerates it.

    `fp16_storage` and `fp16_arithmetic` are the features as ncnn queries them: FP16
    storage buffers (`storageBuffer16BitAccess`, when the device has `VK_KHR_16bit_storage`
    and `VK_KHR_storage_buffer_storage_class`) and FP16 arithmetic (`shaderFloat16`, when
    it is Vulkan 1.1 or newer and has `VK_KHR_shader_float16_int8`), before ncnn's own
    adjustments for known driver bugs.
    """

    uuid: str
    type: str
    vendor_id: int
    device_id: int
    name: str
    api_version: int
    # `driverVersion`, encoded as its vendor chooses.
    driver_version: int
    fp16_storage: bool
    fp16_arithmetic: bool
    # The largest device-local heap: its index and size, and whether the device reports
    # its budget (VK_EXT_memory_budget).
    heap_index: int | None
    heap_bytes: int | None
    memory_budget: bool


def loader_path() -> Path:
    """`vulkan-1.dll` in the System32 folder, as Windows itself names that folder."""
    buffer = ctypes.create_unicode_buffer(260)
    length = ctypes.windll.kernel32.GetSystemDirectoryW(buffer, len(buffer))
    folder = buffer.value if 0 < length < len(buffer) else os.path.join("C:\\Windows", "System32")
    return Path(folder) / "vulkan-1.dll"


class VulkanInstance:
    """A Vulkan 1.1 instance on the System32 loader. Raises VulkanUnavailable."""

    def __init__(self) -> None:
        path = loader_path()
        try:
            self._vk = ctypes.WinDLL(str(path))
        except OSError as error:
            detail = f"{path.name} doesn't load: {error}"
            raise VulkanUnavailable("no_vulkan_driver", detail) from error
        self._declare()
        app = _ApplicationInfo(
            sType=_STRUCTURE_TYPE_APPLICATION_INFO,
            pApplicationName=b"MintMancer",
            pEngineName=b"MintMancer",
            apiVersion=VK_API_VERSION_1_1,
        )
        info = _InstanceCreateInfo(
            sType=_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, pApplicationInfo=ctypes.pointer(app)
        )
        self._instance = c_void_p()
        result = self._vk.vkCreateInstance(byref(info), None, byref(self._instance))
        if result != VK_SUCCESS:
            code = (
                "no_vulkan_driver" if result == VK_ERROR_INCOMPATIBLE_DRIVER else "detection_failed"
            )
            raise VulkanUnavailable(code, f"vkCreateInstance failed with {result}")

    def _declare(self) -> None:
        vk = self._vk
        vk.vkCreateInstance.restype = c_int32
        vk.vkCreateInstance.argtypes = [c_void_p, c_void_p, POINTER(c_void_p)]
        vk.vkDestroyInstance.restype = None
        vk.vkDestroyInstance.argtypes = [c_void_p, c_void_p]
        vk.vkEnumeratePhysicalDevices.restype = c_int32
        vk.vkEnumeratePhysicalDevices.argtypes = [c_void_p, POINTER(c_uint32), c_void_p]
        vk.vkEnumerateDeviceExtensionProperties.restype = c_int32
        vk.vkEnumerateDeviceExtensionProperties.argtypes = [
            c_void_p,
            c_char_p,
            POINTER(c_uint32),
            c_void_p,
        ]
        for name in (
            "vkGetPhysicalDeviceProperties2",
            "vkGetPhysicalDeviceFeatures2",
            "vkGetPhysicalDeviceMemoryProperties2",
        ):
            function = getattr(vk, name)
            function.restype = None
            function.argtypes = [c_void_p, c_void_p]

    def destroy(self) -> None:
        if self._instance:
            self._vk.vkDestroyInstance(self._instance, None)
            self._instance = c_void_p()

    def physical_devices(self) -> list[PhysicalDevice]:
        """Every physical device, in the loader's enumeration order, CPU-type ones too."""
        return [self._describe(handle) for handle in self._handles()]

    def heap_budget(self, index: int) -> tuple[int, int] | None:
        """`heapBudget` and `heapUsage` of the device-local heap of the `index`-th physical
        device, in bytes, or None when it has no such heap or no budget."""
        handles = self._handles()
        if not 0 <= index < len(handles):
            return None
        device = self._describe(handles[index])
        if device.heap_index is None or not device.memory_budget:
            return None
        budget = self._budget(handles[index])
        return budget.heapBudget[device.heap_index], budget.heapUsage[device.heap_index]

    def _handles(self) -> list[c_void_p]:
        count = c_uint32(0)
        self._check(self._vk.vkEnumeratePhysicalDevices(self._instance, byref(count), None))
        handles = (c_void_p * count.value)()
        result = self._vk.vkEnumeratePhysicalDevices(self._instance, byref(count), handles)
        if result not in (VK_SUCCESS, VK_INCOMPLETE):
            self._check(result)
        return [c_void_p(handles[i]) for i in range(count.value)]

    def _describe(self, handle: c_void_p) -> PhysicalDevice:
        ids = _PhysicalDeviceIdProperties(sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_ID_PROPERTIES)
        properties = _PhysicalDeviceProperties2(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2,
            pNext=ctypes.cast(ctypes.pointer(ids), c_void_p),
        )
        self._vk.vkGetPhysicalDeviceProperties2(handle, byref(properties))
        p = properties.properties
        extensions = self._extensions(handle)
        storage, arithmetic = self._fp16_features(handle, p.apiVersion, extensions)
        heap_index, heap_bytes = _device_local_heap(self._memory(handle))
        return PhysicalDevice(
            uuid=_uuid(bytes(ids.deviceUUID)),
            type=DEVICE_TYPES.get(p.deviceType, "other"),
            vendor_id=p.vendorID,
            device_id=p.deviceID,
            name=p.deviceName.decode("utf-8", "replace"),
            api_version=p.apiVersion,
            driver_version=p.driverVersion,
            fp16_storage=storage,
            fp16_arithmetic=arithmetic,
            heap_index=heap_index,
            heap_bytes=heap_bytes,
            memory_budget=b"VK_EXT_memory_budget" in extensions,
        )

    def _extensions(self, handle: c_void_p) -> set[bytes]:
        count = c_uint32(0)
        enumerate_ = self._vk.vkEnumerateDeviceExtensionProperties
        self._check(enumerate_(handle, None, byref(count), None))
        found = (_ExtensionProperties * count.value)()
        result = enumerate_(handle, None, byref(count), found)
        if result not in (VK_SUCCESS, VK_INCOMPLETE):
            self._check(result)
        return {found[i].extensionName for i in range(count.value)}

    def _fp16_features(
        self, handle: c_void_p, api_version: int, extensions: set[bytes]
    ) -> tuple[bool, bool]:
        """FP16 storage and arithmetic, queried only when ncnn would query them."""
        has_storage = {b"VK_KHR_16bit_storage", b"VK_KHR_storage_buffer_storage_class"}
        query_storage = has_storage <= extensions
        query_float16 = (
            api_version >= VK_API_VERSION_1_1 and b"VK_KHR_shader_float16_int8" in extensions
        )
        storage = _PhysicalDevice16BitStorageFeatures(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES
        )
        float16 = _PhysicalDeviceShaderFloat16Int8Features(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES
        )
        chain: c_void_p | None = None
        if query_storage:
            chain = ctypes.cast(ctypes.pointer(storage), c_void_p)
        if query_float16:
            float16.pNext = chain
            chain = ctypes.cast(ctypes.pointer(float16), c_void_p)
        features = _PhysicalDeviceFeatures2(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, pNext=chain
        )
        self._vk.vkGetPhysicalDeviceFeatures2(handle, byref(features))
        return (
            query_storage and bool(storage.storageBuffer16BitAccess),
            query_float16 and bool(float16.shaderFloat16),
        )

    def _memory(self, handle: c_void_p) -> _PhysicalDeviceMemoryProperties:
        memory = _PhysicalDeviceMemoryProperties2(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2
        )
        self._vk.vkGetPhysicalDeviceMemoryProperties2(handle, byref(memory))
        return memory.memoryProperties

    def _budget(self, handle: c_void_p) -> _PhysicalDeviceMemoryBudgetProperties:
        budget = _PhysicalDeviceMemoryBudgetProperties(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_BUDGET_PROPERTIES
        )
        memory = _PhysicalDeviceMemoryProperties2(
            sType=_STRUCTURE_TYPE_PHYSICAL_DEVICE_MEMORY_PROPERTIES_2,
            pNext=ctypes.cast(ctypes.pointer(budget), c_void_p),
        )
        self._vk.vkGetPhysicalDeviceMemoryProperties2(handle, byref(memory))
        return budget

    @staticmethod
    def _check(result: int) -> None:
        if result != VK_SUCCESS:
            raise VulkanUnavailable("detection_failed", f"a Vulkan call failed with {result}")


def _device_local_heap(memory: _PhysicalDeviceMemoryProperties) -> tuple[int | None, int | None]:
    heaps = [
        (memory.memoryHeaps[i].size, i)
        for i in range(min(memory.memoryHeapCount, _MAX_MEMORY_HEAPS))
        if memory.memoryHeaps[i].flags & _MEMORY_HEAP_DEVICE_LOCAL_BIT
    ]
    if not heaps:
        return None, None
    size, index = max(heaps)
    return index, size


def _uuid(raw: bytes) -> str:
    text = raw.hex()
    return f"{text[:8]}-{text[8:12]}-{text[12:16]}-{text[16:20]}-{text[20:]}"
