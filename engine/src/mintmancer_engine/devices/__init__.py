"""Device detection, with no Runtime installed.

NVIDIA GPUs are found with ``nvidia-smi``, which every NVIDIA driver installs. It
reports each GPU's name, total memory and the driver version without CUDA or a
Runtime. The CPU is always a usable Device.
"""

import logging
import os
import platform
import subprocess
from dataclasses import dataclass, field
from pathlib import Path

logger = logging.getLogger(__name__)

# The oldest Windows driver that supports CUDA 12.8 (GA), the CUDA version of the
# PyTorch build MintMancer uses. Older drivers can't run that build.
MIN_DRIVER_VERSION = "570.65"

_NVIDIA_SMI_TIMEOUT_SECONDS = 15


@dataclass(frozen=True)
class DeviceReason:
    code: str
    params: dict[str, str] = field(default_factory=dict[str, str])


@dataclass(frozen=True)
class Device:
    id: str
    kind: str
    name: str | None = None
    memory_bytes: int | None = None
    # Free memory when the Devices were detected: a snapshot, for sizing a Job's work.
    free_memory_bytes: int | None = None
    driver_version: str | None = None
    reason: DeviceReason | None = None

    @property
    def usable(self) -> bool:
        return self.reason is None


def detect_devices() -> list[Device]:
    """Every detected Device: NVIDIA GPUs (or why there is none), then the CPU."""
    return [*_detect_nvidia_gpus(), _cpu()]


def _nvidia_smi_path() -> Path | None:
    """The driver's own copy of nvidia-smi, from fixed locations only (never PATH)."""
    system_root = Path(os.environ.get("SystemRoot", r"C:\Windows"))
    program_files = Path(os.environ.get("ProgramFiles", r"C:\Program Files"))
    candidates = [
        system_root / "System32" / "nvidia-smi.exe",
        program_files / "NVIDIA Corporation" / "NVSMI" / "nvidia-smi.exe",
    ]
    return next((path for path in candidates if path.is_file()), None)


def _detect_nvidia_gpus() -> list[Device]:
    smi = _nvidia_smi_path()
    if smi is None:
        return [Device(id="cuda", kind="cuda", reason=DeviceReason("no_nvidia_gpu"))]
    try:
        result = subprocess.run(  # noqa: S603  # fixed executable and arguments, no shell
            [
                str(smi),
                "--query-gpu=index,name,memory.total,memory.free,driver_version",
                "--format=csv,noheader,nounits",
            ],
            capture_output=True,
            text=True,
            timeout=_NVIDIA_SMI_TIMEOUT_SECONDS,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        logger.exception("nvidia-smi could not be run")
        return [Device(id="cuda", kind="cuda", reason=DeviceReason("detection_failed"))]

    if result.returncode != 0:
        # nvidia-smi exits non-zero when the driver finds no GPU, or when the driver is
        # broken. Both mean there is no usable NVIDIA GPU; the log keeps the detail.
        logger.warning("nvidia-smi exited with %s: %s", result.returncode, result.stdout.strip())
        return [Device(id="cuda", kind="cuda", reason=DeviceReason("detection_failed"))]

    try:
        gpus = [_parse_gpu_line(line) for line in result.stdout.splitlines() if line.strip()]
    except ValueError:
        logger.exception("Unexpected nvidia-smi output: %r", result.stdout)
        return [Device(id="cuda", kind="cuda", reason=DeviceReason("detection_failed"))]
    if not gpus:
        return [Device(id="cuda", kind="cuda", reason=DeviceReason("no_nvidia_gpu"))]
    return gpus


def _parse_gpu_line(line: str) -> Device:
    index, name, memory_mib, free_mib, driver = (part.strip() for part in line.split(","))
    reason = None
    if _version_key(driver) < _version_key(MIN_DRIVER_VERSION):
        reason = DeviceReason("driver_too_old", {"found": driver, "required": MIN_DRIVER_VERSION})
    return Device(
        id=f"cuda:{int(index)}",
        kind="cuda",
        name=name,
        memory_bytes=int(memory_mib) * 1024 * 1024,
        free_memory_bytes=int(free_mib) * 1024 * 1024,
        driver_version=driver,
        reason=reason,
    )


def _version_key(version: str) -> tuple[int, ...]:
    return tuple(int(part) for part in version.split("."))


def _cpu() -> Device:
    return Device(id="cpu", kind="cpu", name=_cpu_name())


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
