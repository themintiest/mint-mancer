"""Packages: finding installed Runtime and Model packages, reading their manifests, and
which of their folders go on the import path.

Read-only. This module imports no other Engine module and no Runtime: a Package carries
files and their description, never code.
"""

from mintmancer_engine.packages.discovery import (
    InstalledPackage,
    PackageProblem,
    discover_packages,
)
from mintmancer_engine.packages.import_paths import sound_import_paths
from mintmancer_engine.packages.manifest import (
    MANIFEST_NAME,
    InvalidManifest,
    License,
    Manifest,
    ModelEntry,
    RuntimeEntry,
    RuntimeWeights,
)

__all__ = [
    "MANIFEST_NAME",
    "InstalledPackage",
    "InvalidManifest",
    "License",
    "Manifest",
    "ModelEntry",
    "PackageProblem",
    "RuntimeEntry",
    "RuntimeWeights",
    "discover_packages",
    "sound_import_paths",
]
