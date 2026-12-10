"""Packages: finding installed Runtime and Model packages and reading their manifests.

Read-only. This module imports no other Engine module and no Runtime: a Package carries
files and their description, never code.
"""

from mintmancer_engine.packages.discovery import (
    InstalledPackage,
    PackageProblem,
    discover_packages,
)
from mintmancer_engine.packages.manifest import (
    MANIFEST_NAME,
    InvalidManifest,
    License,
    Manifest,
    ModelEntry,
    RuntimeEntry,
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
    "discover_packages",
]
