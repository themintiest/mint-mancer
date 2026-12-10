"""What the Engine can run: installed Packages, available Runtimes and usable Models.

Checked once, when the Engine starts; the App restarts the Engine after any Package change.
A Model is usable only when its Model package is sound, the registry has an implementation
for its (Architecture, Runtime), and that Runtime is available. Reasons are protocol codes.
"""

import logging
from collections.abc import Iterable
from dataclasses import dataclass, field
from pathlib import Path

from mintmancer_engine.architectures import REGISTRY, RUNTIME_CHECKS, Model, RuntimeCheck
from mintmancer_engine.packages import (
    InstalledPackage,
    License,
    Manifest,
    ModelEntry,
    PackageProblem,
    discover_packages,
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
    model: Model
    content_type: str
    package: str
    license: LicenseFiles
    reason: Reason | None


@dataclass(frozen=True)
class Availability:
    packages: tuple[PackageStatus, ...]
    runtimes: tuple[RuntimeStatus, ...]
    models: tuple[ModelStatus, ...]

    def usable_model(self, model_id: str) -> Model | None:
        """The usable Model with this id, or None."""
        return next(
            (s.model for s in self.models if s.model.id == model_id and s.reason is None), None
        )


def check_availability(packages_dir: Path | None, engine_version: str) -> Availability:
    """Discover the installed Packages and check what is usable."""
    installed = discover_packages(packages_dir, engine_version)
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
            status.model.id,
            "usable" if status.reason is None else status.reason.code,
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


def _providers(installed: list[InstalledPackage]) -> list[InstalledPackage]:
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
        current = chosen.get(status.model.id)
        if current is not None:
            logger.warning("Model %s is in several Packages", status.model.id)
        if current is None or (current.reason is not None and status.reason is None):
            chosen[status.model.id] = status
    return tuple(chosen.values())


def _reason(problem: PackageProblem | None) -> Reason | None:
    return None if problem is None else Reason(PACKAGE_PROBLEM_CODES[problem])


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
    reason = _reason(package.problem)
    if reason is None and (entry.architecture, entry.runtime) not in REGISTRY:
        reason = Reason("unsupported")
    if reason is None and entry.runtime not in available:
        reason = Reason("runtime_unavailable", {"runtime": entry.runtime})
    return ModelStatus(
        model=Model(
            id=entry.id,
            architecture=entry.architecture,
            runtime=entry.runtime,
            native_scale=entry.native_scale,
            weights=package.folder / entry.weights,
            weights_sha256=manifest.files[entry.weights],
        ),
        content_type=entry.content_type,
        package=package.id,
        license=_license(package, entry.license),
        reason=reason,
    )
