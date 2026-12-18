"""The Microsoft Visual C++ runtime that ships next to mintmancer.exe, and the App's notice
for every copy of that runtime the installer ships outside Packages.

The App's release build links against msvcp140.dll, vcruntime140.dll and vcruntime140_1.dll,
which a clean Windows may not have, and the installer is per-user, so it can't run
Microsoft's redistributable installer. The files are copied from the Visual Studio that
builds the App, on every build, and are never committed.
"""

import json
import logging
import os
import re
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path

logger = logging.getLogger("build_payload")

NOTICE = (
    Path(__file__).resolve().parent.parent
    / "app"
    / "assets"
    / "licenses"
    / "Microsoft-VC-Redist.txt"
)
# What the App's executable and its plugins import from the runtime.
APP_RUNTIME = ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")
# The Visual Studio whose license terms the notice holds, by its product line version
# (Visual Studio 2026 is 18). Another one means updating the notice to its terms first.
LICENSED_VISUAL_STUDIO = ("18", "Visual Studio 2026")
# delvewheel's suffix on the DLLs it bundles into a wheel.
DELVEWHEEL_SUFFIX = re.compile(r"-[0-9a-f]{32}(?=\.dll$)")
NOTICE_ENTRY = re.compile(r"^[a-z0-9_]+\.dll$")


@dataclass(frozen=True)
class Redist:
    """The x64 runtime folders of one Visual Studio's redistributable."""

    version: str
    folders: tuple[Path, ...]

    @property
    def crt(self) -> Path:
        (crt,) = (f for f in self.folders if f.name.endswith(".CRT"))
        return crt

    def runtime_names(self) -> set[str]:
        """The name of every DLL in the redistributable, lowercase."""
        return {p.name.lower() for folder in self.folders for p in folder.glob("*.dll")}


def redist_of(visual_studio: Path) -> Redist:
    """The redistributable that the Visual Studio installed in `visual_studio` builds with."""
    build = visual_studio / "VC" / "Auxiliary" / "Build" / "Microsoft.VCRedistVersion.default.txt"
    version = build.read_text(encoding="utf-8").strip()
    x64 = visual_studio / "VC" / "Redist" / "MSVC" / version / "x64"
    folders = tuple(sorted(f for f in x64.glob("Microsoft.VC*.*") if f.is_dir()))
    if sum(f.name.endswith(".CRT") for f in folders) != 1:
        raise SystemExit(f"Expected one Microsoft.VC*.CRT folder in {x64}, found {folders}")
    return Redist(version, folders)


def find_visual_studio() -> Path:
    """The newest Visual Studio with the C++ tools, which the App's release build uses.
    Fails unless its license terms are the ones the notice holds."""
    vswhere = (
        Path(os.environ["ProgramFiles(x86)"])
        / "Microsoft Visual Studio"
        / "Installer"
        / "vswhere.exe"
    )
    found = subprocess.run(  # noqa: S603  # a fixed tool, with an argument list
        [vswhere, "-latest", "-products", "*", "-format", "json", "-utf8"]
        + ["-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64"],
        check=True,
        stdout=subprocess.PIPE,
        encoding="utf-8",
    ).stdout
    instances = json.loads(found)
    if not instances:
        raise SystemExit("No Visual Studio with the C++ tools found")
    (instance,) = instances
    catalog = instance["catalog"]
    logger.info("%s %s", instance["displayName"], catalog["productDisplayVersion"])
    line_version, licensed = LICENSED_VISUAL_STUDIO
    if catalog["productLineVersion"] != line_version:
        raise SystemExit(
            f"{instance['displayName']} builds the App, but {NOTICE.name} holds the terms of "
            f"{licensed}: update it to this one's terms first"
        )
    return Path(instance["installationPath"])


def copy_app_runtime(redist: Redist, target: Path) -> None:
    """Copy the runtime DLLs the App imports from `redist` into `target`."""
    target.mkdir(parents=True, exist_ok=True)
    for name in APP_RUNTIME:
        shutil.copy2(redist.crt / name, target / name)
    logger.info("Visual C++ runtime %s: %s", redist.version, ", ".join(APP_RUNTIME))


def check_notice(notice: Path, redist: Redist, *shipped: Path) -> None:
    """Fail unless `notice` names exactly the runtime DLLs found in the folders `shipped`,
    by their names without delvewheel's suffix."""
    names = redist.runtime_names()
    found = {
        DELVEWHEEL_SUFFIX.sub("", p.name.lower())
        for folder in shipped
        for p in folder.rglob("*.dll")
    }
    shipping = found & names
    named = {
        line.strip().lower()
        for line in notice.read_text(encoding="utf-8").splitlines()
        if NOTICE_ENTRY.match(line.strip().lower())
    }
    if shipping != named:
        raise SystemExit(
            f"{notice.name} names {sorted(named)}, but the installer ships {sorted(shipping)} "
            "of the Visual C++ runtime outside Packages"
        )
