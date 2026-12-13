"""What the Engine can run: installed Packages, available Runtimes and usable Models.

Checked once, when the Engine starts; the App restarts the Engine after any Package change.
A Model is usable only when its Model package is sound and one of the Runtimes it has
weights for is available and has an implementation in the registry for its Architecture.
It then runs on the first such Runtime, in its manifest's order. Reasons are protocol codes.
"""

import logging
from collections.abc import Iterable, Sequence
from dataclasses import dataclass, field
from pathlib import Path

from mintmancer_engine.architectures import (
    REGISTRY,
    RUNTIME_CHECKS,
    Model,
    RuntimeCheck,
    WeightsFile,
)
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
class ModelStatus:
    id: str
    architecture: str
    # Every Runtime the Model has weights for, in its manifest's order.
    runtimes: tuple[str, ...]
    native_scale: int
    content_type: str
    package: str
    license: LicenseFiles
    # The Model as it runs on its first available Runtime; None when it is unusable.
    runnable: Model | None
    reason: Reason | None


@dataclass(frozen=True)
class Availability:
    packages: tuple[PackageStatus, ...]
    runtimes: tuple[RuntimeStatus, ...]
    models: tuple[ModelStatus, ...]

    def usable_model(self, model_id: str) -> Model | None:
        """The usable Model with this id, or None."""
        return next((s.runnable for s in self.models if s.id == model_id and s.runnable), None)


def check_availability(installed: Sequence[InstalledPackage]) -> Availability:
    """Check what of the installed Packages, as discovery found them, is usable."""
    runtimes = tuple(
        RuntimeStatus(runtime_id, None if _works(runtime_id, check) else Reason("import_failed"))
        for runtime_id, check in RUNTIME_CHECKS.items()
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
            f"usable on {status.runnable.runtime}" if status.runnable else _code(status.reason),
        )
    return Availability(
        packages=tuple(_package_status(package) for package in installed),
        runtimes=runtimes,
        models=models,
    )


def _works(runtime_id: str, check: RuntimeCheck) -> bool:
    """Run a Runtime's check. A check that raises means the Runtime doesn't work."""
    try:
        return check()
    except Exception:
        logger.exception("The check of Runtime %s failed", runtime_id)
        return False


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
    chosen = next((w for w in supported if w.runtime in available), None)
    reason = _reason(package.problem)
    if reason is None and not supported:
        reason = Reason("unsupported")
    if reason is None and chosen is None:
        reason = Reason("runtime_unavailable")
    return ModelStatus(
        id=entry.id,
        architecture=entry.architecture,
        runtimes=tuple(w.runtime for w in entry.weights),
        native_scale=entry.native_scale,
        content_type=entry.content_type,
        package=package.id,
        license=_license(package, entry.license),
        runnable=_runnable(package, manifest, entry, chosen) if reason is None and chosen else None,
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
