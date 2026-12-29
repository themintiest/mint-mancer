"""What the Engine can run: Devices, installed Packages, available Runtimes and usable Models.

Checked once, when the Engine starts; the App restarts the Engine after any Package change.
A Device is usable when an available Runtime can use it. A Model is usable only when its
Model package is sound and one of the Runtimes it has weights for is available and has an
implementation in the registry for its Architecture. Each Job then runs on the most
preferred of those Runtimes that can use the Job's Device (`RUNTIME_PREFERENCE`), and on one
that is slow there only when there is no other. Reasons are protocol codes.
"""

import logging
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from mintmancer_engine.architectures import (
    REGISTRY,
    RUNTIME_CHECKS,
    Model,
    RuntimeCheck,
    RuntimeReport,
    WeightsFile,
)
from mintmancer_engine.devices import Device, detect_devices
from mintmancer_engine.packages import (
    InstalledPackage,
    License,
    Manifest,
    ModelEntry,
    PackageProblem,
    RuntimeWeights,
)

logger = logging.getLogger(__name__)

PACKAGE_PROBLEM_CODES: dict[PackageProblem, str] = {
    PackageProblem.INVALID_MANIFEST: "invalid_manifest",
    PackageProblem.INCOMPATIBLE_VERSION: "incompatible_version",
    PackageProblem.MISSING_FILES: "missing_files",
}


# Device kind -> the Runtimes a Job on such a Device prefers, most preferred first: PyTorch on
# a CUDA GPU before ncnn on Vulkan, as it is faster in FP16; on the CPU ncnn, which is faster
# there, before PyTorch. Runtimes not named come after these, in the order of the Model's
# Model package. A Runtime whose check reports the Device as slow for it, as PyTorch's does a
# GPU without fast FP16, comes after every other. PyTorch is an optional Package: without it,
# ncnn is the only Runtime for a GPU.
RUNTIME_PREFERENCE: dict[str, tuple[str, ...]] = {
    "gpu": ("torch", "ncnn"),
    "cpu": ("ncnn", "torch"),
}


@dataclass(frozen=True)
class Reason:
    """Why something can't be used: a protocol code and its parameters."""

    code: str
    params: dict[str, str] = field(default_factory=dict[str, str])


@dataclass(frozen=True)
class LicenseFiles:
    """A license identifier and the absolute paths of its text files."""

    id: str
    files: tuple[Path, ...]


@dataclass(frozen=True)
class PackageStatus:
    id: str
    version: str
    # None when the manifest can't be read.
    kind: str | None
    license: LicenseFiles | None
    reason: Reason | None


@dataclass(frozen=True)
class RuntimeStatus:
    id: str
    reason: Reason | None


@dataclass(frozen=True)
class DeviceStatus:
    device: Device
    # The available Runtimes that can use it, in RUNTIME_CHECKS' order.
    runtimes: tuple[str, ...]
    reason: Reason | None
    # Those of `runtimes` that aren't fast on it.
    slow_runtimes: frozenset[str] = frozenset()


@dataclass(frozen=True)
class ModelStatus:
    id: str
    architecture: str
    # Every Runtime the Model has weights for, in its manifest's order.
    runtimes: tuple[str, ...]
    native_scale: int
    content_type: str
    package: str
    license: LicenseFiles
    # The Model as it runs on each available Runtime that has an implementation for it, in
    # its manifest's order; empty when it is unusable.
    runnable: Mapping[str, Model]
    reason: Reason | None


@dataclass(frozen=True)
class Availability:
    devices: tuple[DeviceStatus, ...]
    packages: tuple[PackageStatus, ...]
    runtimes: tuple[RuntimeStatus, ...]
    models: tuple[ModelStatus, ...]

    def device(self, device_id: str) -> DeviceStatus | None:
        """The Device with this id, usable or not, or None."""
        return next((s for s in self.devices if s.device.id == device_id), None)

    def model_usable(self, model_id: str) -> bool:
        """Whether the Model with this id is usable, on some Device."""
        return any(s.id == model_id and s.runnable for s in self.models)

    def model_for(self, model_id: str, device: DeviceStatus) -> Model | None:
        """The usable Model with this id, as it runs on `device`: on the most preferred
        Runtime that has its weights and can use the Device. None when there is none."""
        status = next((s for s in self.models if s.id == model_id and s.runnable), None)
        if status is None:
            return None
        preferred = RUNTIME_PREFERENCE.get(device.device.kind, ())
        candidates = [r for r in status.runnable if r in device.runtimes]
        candidates.sort(
            key=lambda r: (
                r in device.slow_runtimes,
                preferred.index(r) if r in preferred else len(preferred),
            )
        )
        return status.runnable[candidates[0]] if candidates else None

    def devices_for(self, model_id: str) -> list[str]:
        """The ids of the Devices that the Model with this id can run on."""
        return [s.device.id for s in self.devices if self.model_for(model_id, s) is not None]


def check_availability(installed: Sequence[InstalledPackage]) -> Availability:
    """Detect the Devices and check what of them and of the installed Packages, as discovery
    found them, is usable."""
    devices = detect_devices()
    reports = {
        runtime_id: _report(runtime_id, check, devices)
        for runtime_id, check in RUNTIME_CHECKS.items()
    }
    runtimes = tuple(
        RuntimeStatus(runtime_id, None if report.available else Reason("import_failed"))
        for runtime_id, report in reports.items()
    )
    available = {runtime.id for runtime in runtimes if runtime.reason is None}
    models = _one_per_id(
        _model_status(package, manifest, entry, available)
        for package in _providers(installed)
        if (manifest := package.manifest) is not None
        for entry in manifest.models
    )
    for status in models:
        logger.info(
            "Model %s: %s",
            status.id,
            f"usable on {', '.join(status.runnable)}" if status.runnable else _code(status.reason),
        )
    device_statuses = tuple(_device_status(device, reports) for device in devices)
    for status in device_statuses:
        logger.info(
            "Device %s: %s",
            status.device.id,
            f"usable on {', '.join(status.runtimes)}" if status.runtimes else _code(status.reason),
        )
    return Availability(
        devices=device_statuses,
        packages=tuple(_package_status(package) for package in installed),
        runtimes=runtimes,
        models=models,
    )


def _report(runtime_id: str, check: RuntimeCheck, devices: Sequence[Device]) -> RuntimeReport:
    """Run a Runtime's check. A check that raises means the Runtime doesn't work."""
    try:
        return check(devices)
    except Exception:
        logger.exception("The check of Runtime %s failed", runtime_id)
        return RuntimeReport(available=False)


def _device_status(device: Device, reports: Mapping[str, RuntimeReport]) -> DeviceStatus:
    """A Device is usable when an available Runtime can use it. Otherwise its reason is the
    hardware's, or that of the first available Runtime that refuses it."""
    if device.reason is not None:
        return DeviceStatus(device, (), Reason(device.reason.code, dict(device.reason.params)))
    available = {r: report for r, report in reports.items() if report.available}
    runtimes = tuple(r for r, report in available.items() if device.id not in report.refused)
    if runtimes:
        slow = frozenset(r for r in runtimes if device.id in available[r].slow)
        return DeviceStatus(device, runtimes, None, slow)
    refusal = next((report.refused[device.id] for report in available.values()), None)
    reason = (
        Reason("runtime_unavailable")
        if refusal is None
        else Reason(refusal.code, dict(refusal.params))
    )
    return DeviceStatus(device, (), reason)


def _providers(installed: Sequence[InstalledPackage]) -> list[InstalledPackage]:
    """The one installed version of each Package that provides its Models: the newest sound
    one, or else the newest with a readable manifest, so that its Models say why they can't
    be used, or else the newest."""
    by_id: dict[str, list[InstalledPackage]] = {}
    for package in installed:  # Each id's versions come newest first.
        by_id.setdefault(package.id, []).append(package)
    return [
        next(
            (p for p in versions if p.problem is None),
            next((p for p in versions if p.manifest is not None), versions[0]),
        )
        for versions in by_id.values()
    ]


def _one_per_id(statuses: Iterable[ModelStatus]) -> tuple[ModelStatus, ...]:
    """Each Model id once: the first usable one, or else the first."""
    chosen: dict[str, ModelStatus] = {}
    for status in statuses:
        current = chosen.get(status.id)
        if current is not None:
            logger.warning("Model %s is in several Packages", status.id)
        if current is None or (current.reason is not None and status.reason is None):
            chosen[status.id] = status
    return tuple(chosen.values())


def _reason(problem: PackageProblem | None) -> Reason | None:
    return None if problem is None else Reason(PACKAGE_PROBLEM_CODES[problem])


def _code(reason: Reason | None) -> str:
    return "unusable" if reason is None else reason.code


def _license(package: InstalledPackage, license: License) -> LicenseFiles:
    return LicenseFiles(license.id, tuple(package.folder / path for path in license.files))


def _package_status(package: InstalledPackage) -> PackageStatus:
    manifest = package.manifest
    return PackageStatus(
        id=package.id,
        version=package.version,
        kind=None if manifest is None else manifest.kind,
        license=None if manifest is None else _license(package, manifest.license),
        reason=_reason(package.problem),
    )


def _model_status(
    package: InstalledPackage, manifest: Manifest, entry: ModelEntry, available: set[str]
) -> ModelStatus:
    supported = [w for w in entry.weights if (entry.architecture, w.runtime) in REGISTRY]
    runnable = [w for w in supported if w.runtime in available]
    reason = _reason(package.problem)
    if reason is None and not supported:
        reason = Reason("unsupported")
    if reason is None and not runnable:
        reason = Reason("runtime_unavailable")
    return ModelStatus(
        id=entry.id,
        architecture=entry.architecture,
        runtimes=tuple(w.runtime for w in entry.weights),
        native_scale=entry.native_scale,
        content_type=entry.content_type,
        package=package.id,
        license=_license(package, entry.license),
        runnable={}
        if reason is not None
        else {w.runtime: _runnable(package, manifest, entry, w) for w in runnable},
        reason=reason,
    )


def _runnable(
    package: InstalledPackage, manifest: Manifest, entry: ModelEntry, weights: RuntimeWeights
) -> Model:
    """The Model as it runs on the Runtime of `weights`, with those files and checksums."""
    return Model(
        id=entry.id,
        architecture=entry.architecture,
        runtime=weights.runtime,
        native_scale=entry.native_scale,
        weights=tuple(
            WeightsFile(package.folder / path, manifest.files[path]) for path in weights.files
        ),
    )
