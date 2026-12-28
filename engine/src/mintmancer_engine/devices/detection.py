"""Device detection, with no Runtime installed: hardware facts only.

A Device is the hardware: one GPU, or the CPU. GPUs come from the Vulkan probe, a child
process that runs once at startup (`vulkan_probe`), and a GPU's id is its Vulkan
`deviceUUID`, which for NVIDIA equals the CUDA UUID. Physical devices of type CPU are left
out: the CPU is its own Device, `cpu`. `nvidia-smi` adds what only NVIDIA's driver says:
its version. Which Runtimes can use which Devices is for each Runtime's check to say.
"""

import json
import logging
import os
import platform
import subprocess
import sys
from collections.abc import Mapping
from dataclasses import dataclass, field
from pathlib import Path

from mintmancer_engine.devices.vulkan_api import PhysicalDevice
from mintmancer_engine.devices.vulkan_devices import allow_in_process_vulkan

logger = logging.getLogger(__name__)

PROBE_MODULE = "mintmancer_engine.devices.vulkan_probe"
# The probe takes about 0.15 s; the margin covers a slow first driver load.
_PROBE_TIMEOUT_SECONDS = 10
_NVIDIA_SMI_TIMEOUT_SECONDS = 15
# For a Job's free-memory snapshot, which takes about 30 ms: when it takes far longer, the
# Job goes on with Vulkan's figure alone.
_NVIDIA_SMI_SNAPSHOT_TIMEOUT_SECONDS = 3
NVIDIA = 0x10DE
INTEL = 0x8086

GPU = "gpu"
CPU = "cpu"


@dataclass(frozen=True)
class DeviceReason:
    code: str
    params: dict[str, str] = field(default_factory=dict[str, str])


@dataclass(frozen=True)
class Device:
    """A Device and its hardware facts.

    `reason` is set only on the entry that stands for the GPUs that weren't found, which has
    no name: why there is none. `gpu_type` is a GPU's Vulkan device type: `discrete`,
    `integrated`, `virtual` or `other`. The FP16 features are a GPU's, as the probe reports them.
    """

    id: str
    kind: str
    name: str | None = None
    memory_bytes: int | None = None
    vendor_id: int | None = None
    device_id: int | None = None
    gpu_type: str | None = None
    vulkan_api_version: int | None = None
    fp16_storage: bool = False
    fp16_arithmetic: bool = False
    # The NVIDIA driver's version, from nvidia-smi.
    driver_version: str | None = None
    reason: DeviceReason | None = None


def detect_devices() -> list[Device]:
    """Every Device: the GPUs the Vulkan probe found (or why there is none), then the CPU."""
    return [*_gpus(), Device(id=CPU, kind=CPU, name=_cpu_name())]


def _gpus() -> list[Device]:
    probed = _run_probe()
    if isinstance(probed, DeviceReason):
        return [Device(id=GPU, kind=GPU, reason=probed)]
    allow_in_process_vulkan()
    # Discrete GPUs first: the loader lists the one that drives the display first, often an
    # integrated GPU on a laptop, and the App offers the first usable discrete GPU.
    found = _without_repeats([d for d in probed if d.type != "cpu"])
    gpus = sorted(found, key=lambda d: d.type != "discrete")
    if not gpus:
        return [Device(id=GPU, kind=GPU, reason=DeviceReason("no_gpu"))]
    drivers = _nvidia_driver_versions() if any(d.vendor_id == NVIDIA for d in gpus) else {}
    for gpu in gpus:
        nvidia_smi = f", nvidia-smi {drivers[gpu.uuid]}" if gpu.uuid in drivers else ""
        logger.info(
            "GPU %s: %s (%s), driver %s%s",
            gpu.uuid,
            gpu.name,
            gpu.type,
            _driver_version_text(gpu.vendor_id, gpu.driver_version),
            nvidia_smi,
        )
    return [
        Device(
            id=gpu.uuid,
            kind=GPU,
            name=gpu.name,
            memory_bytes=gpu.heap_bytes,
            vendor_id=gpu.vendor_id,
            device_id=gpu.device_id,
            gpu_type=gpu.type,
            vulkan_api_version=gpu.api_version,
            fp16_storage=gpu.fp16_storage,
            fp16_arithmetic=gpu.fp16_arithmetic,
            driver_version=drivers.get(gpu.uuid),
        )
        for gpu in gpus
    ]


def _without_repeats(gpus: list[PhysicalDevice]) -> list[PhysicalDevice]:
    """The GPUs with each `deviceUUID` once: the Vulkan loader can list one GPU twice, as seen
    in Windows Sandbox. The first entry stays, the one that every lookup by UUID finds."""
    kept: dict[str, PhysicalDevice] = {}
    for gpu in gpus:
        if gpu.uuid in kept:
            logger.warning(
                "Vulkan lists GPU %s (%s) more than once; left out the repeated entry",
                gpu.uuid,
                gpu.name,
            )
        else:
            kept[gpu.uuid] = gpu
    return list(kept.values())


def _driver_version_text(vendor_id: int, version: int) -> str:
    """A Vulkan `driverVersion` as its vendor writes it: NVIDIA's 10.8.8.6 bits, Intel's
    18.14 bits on Windows, and Vulkan's own major.minor.patch for every other vendor."""
    if vendor_id == NVIDIA:
        parts = (version >> 22, (version >> 14) & 0xFF, (version >> 6) & 0xFF, version & 0x3F)
    elif vendor_id == INTEL:
        parts = (version >> 14, version & 0x3FFF)
    else:
        parts = ((version >> 22) & 0x7F, (version >> 12) & 0x3FF, version & 0xFFF)
    return ".".join(str(part) for part in parts)


def _run_probe() -> list[PhysicalDevice] | DeviceReason:
    """The physical devices the probe found, or why there are none."""
    # -B: the probe, like the Engine, writes no bytecode.
    command = [sys.executable, "-I", "-B", "-m", PROBE_MODULE]
    try:
        result = subprocess.run(  # noqa: S603  # the Engine's own Python on a fixed module
            command,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=_PROBE_TIMEOUT_SECONDS,
            check=False,
        )
    except subprocess.TimeoutExpired:
        logger.warning("The Vulkan probe didn't finish within %s s", _PROBE_TIMEOUT_SECONDS)
        return DeviceReason("detection_failed")
    except OSError:
        logger.exception("The Vulkan probe could not be run")
        return DeviceReason("detection_failed")
    if result.returncode != 0:
        logger.warning(
            "The Vulkan probe exited with %s: %s", _exit_code(result.returncode), result.stderr
        )
        return DeviceReason("detection_failed")
    try:
        # The probe's report is its last line; a driver may have printed before it.
        lines = [line for line in result.stdout.splitlines() if line.strip()]
        return _parse_probe(json.loads(lines[-1] if lines else ""))
    except (ValueError, TypeError, KeyError):
        logger.exception("Unexpected output from the Vulkan probe: %r", result.stdout)
        return DeviceReason("detection_failed")


def _parse_probe(output: Mapping[str, object]) -> list[PhysicalDevice] | DeviceReason:
    if "unavailable" in output:
        logger.info("Vulkan is unavailable: %s", output.get("detail"))
        no_driver = output["unavailable"] == "no_vulkan_driver"
        return DeviceReason("no_vulkan_driver" if no_driver else "detection_failed")
    devices = output["devices"]
    if not isinstance(devices, list):
        raise TypeError("devices must be a list")
    return [_physical_device(entry) for entry in devices]  # pyright: ignore[reportUnknownVariableType, reportUnknownArgumentType]  # checked field by field


def _physical_device(entry: Mapping[str, object]) -> PhysicalDevice:
    def typed[T](name: str, kind: type[T]) -> T:
        value = entry[name]
        if not isinstance(value, kind) or (kind is int and isinstance(value, bool)):
            raise TypeError(f"{name} must be {kind.__name__}")
        return value

    def optional_int(name: str) -> int | None:
        return None if entry[name] is None else typed(name, int)

    return PhysicalDevice(
        uuid=typed("uuid", str),
        type=typed("type", str),
        vendor_id=typed("vendor_id", int),
        device_id=typed("device_id", int),
        name=typed("name", str),
        api_version=typed("api_version", int),
        driver_version=typed("driver_version", int),
        fp16_storage=typed("fp16_storage", bool),
        fp16_arithmetic=typed("fp16_arithmetic", bool),
        heap_index=optional_int("heap_index"),
        heap_bytes=optional_int("heap_bytes"),
        memory_budget=typed("memory_budget", bool),
    )


def _exit_code(code: int) -> str:
    """An exit code as Windows writes it: an NTSTATUS such as 0xC0000005 in hex."""
    return f"0x{code & 0xFFFFFFFF:08X}" if code < 0 or code > 0xFFFF else str(code)


def _nvidia_smi_path() -> Path | None:
    """The driver's own copy of nvidia-smi, from fixed locations only (never PATH)."""
    system_root = Path(os.environ.get("SystemRoot", r"C:\Windows"))
    program_files = Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
    candidates = [
        system_root / "System32" / "nvidia-smi.exe",
        program_files / "NVIDIA Corporation" / "NVSMI" / "nvidia-smi.exe",
    ]
    return next((path for path in candidates if path.is_file()), None)


def _nvidia_driver_versions() -> dict[str, str]:
    """The NVIDIA driver's version for each NVIDIA GPU, by its UUID; empty when unknown."""
    return _query_nvidia_smi("driver_version", _NVIDIA_SMI_TIMEOUT_SECONDS)


def nvidia_free_memory_bytes(uuid: str) -> int | None:
    """The free memory of the NVIDIA GPU with this UUID, as its driver reports it, counting
    what every process uses. None when nvidia-smi is missing, fails, is slow or doesn't
    list the GPU."""
    free = _query_nvidia_smi("memory.free", _NVIDIA_SMI_SNAPSHOT_TIMEOUT_SECONDS).get(uuid)
    try:
        return None if free is None else int(free.removesuffix(" MiB")) * 1024 * 1024
    except ValueError:
        logger.warning("Unexpected free memory from nvidia-smi: %r", free)
        return None


def _query_nvidia_smi(field: str, timeout: float) -> dict[str, str]:
    """nvidia-smi's value of `field` for each NVIDIA GPU, by its UUID; empty when unknown."""
    smi = _nvidia_smi_path()
    if smi is None:
        logger.warning("nvidia-smi isn't installed")
        return {}
    try:
        result = subprocess.run(  # noqa: S603  # fixed executable and arguments, no shell
            [str(smi), f"--query-gpu=uuid,{field}", "--format=csv,noheader"],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        logger.exception("nvidia-smi could not be run")
        return {}
    if result.returncode != 0:
        logger.warning("nvidia-smi exited with %s: %s", result.returncode, result.stdout.strip())
        return {}
    values: dict[str, str] = {}
    for line in result.stdout.splitlines():
        uuid, _, value = line.partition(",")
        if value.strip():
            values[uuid.strip().lower().removeprefix("gpu-")] = value.strip()
    return values


def _cpu_name() -> str:
    try:
        import winreg

        with winreg.OpenKey(
            winreg.HKEY_LOCAL_MACHINE, r"HARDWARE\DESCRIPTION\System\CentralProcessor\0"
        ) as key:
            name, _ = winreg.QueryValueEx(key, "ProcessorNameString")
            if isinstance(name, str) and name.strip():
                return name.strip()
    except (ImportError, OSError):
        pass
    return platform.processor() or "CPU"
