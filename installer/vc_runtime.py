"""The Microsoft Visual C++ runtime that ships next to mintmancer.exe, the App's notice for
every copy of that runtime the installer ships outside Packages, and the texts that must name
every one it ships: the license's additional permission and the terms Setup asks to accept.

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

REPO = Path(__file__).resolve().parent.parent
NOTICE = REPO / "app" / "assets" / "licenses" / "Microsoft-VC-Redist.txt"
PERMISSION = REPO / "LICENSE-ADDITIONAL-PERMISSION.md"
# The terms on Setup's license page, one file per language.
TERMS = tuple(
    REPO / "installer" / "terms" / f"vc-runtime-{language}.txt"
    for language in ("english", "vietnamese")
)
APP_EXE = REPO / "app" / "build" / "windows" / "x64" / "runner" / "Release" / "mintmancer.exe"
# What the App's executable and its plugins import from the runtime.
APP_RUNTIME = ("msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll")
# The Visual Studio whose license terms the notice holds, by its product line version
# (Visual Studio 2026 is 18). Another one means updating the notice to its terms first.
LICENSED_VISUAL_STUDIO = ("18", "Visual Studio 2026")
# delvewheel's suffix on the DLLs it bundles into a wheel.
DELVEWHEEL_SUFFIX = re.compile(r"-[0-9a-f]{32}(?=\.dll$)")
NOTICE_ENTRY = re.compile(r"^[a-z0-9_]+\.dll$")
DLL_NAME = re.compile(r"\b[a-z0-9_]+\.dll\b")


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


def linker_version(binary: Path) -> tuple[int, int]:
    """The version of the linker that built the Windows executable or DLL `binary`, which is
    that of its MSVC toolset, from its PE optional header."""
    data = binary.read_bytes()
    pe = int.from_bytes(data[0x3C:0x40], "little")
    if data[:2] != b"MZ" or data[pe : pe + 4] != b"PE\0\0":
        raise SystemExit(f"{binary.name} is not a Windows executable")
    optional = pe + 4 + 20
    return data[optional + 2], data[optional + 3]


def check_app_toolset(redist: Redist, app_exe: Path) -> None:
    """Fail unless `redist` is at least as new as the toolset that linked the App: an older
    runtime than its toolset may not load it."""
    if not app_exe.is_file():
        raise SystemExit(f"{app_exe} is missing: run `flutter build windows --release` in app/")
    built_with = linker_version(app_exe)
    major, minor = (int(part) for part in redist.version.split(".")[:2])
    if (major, minor) < built_with:
        raise SystemExit(
            f"{app_exe.name} was linked by MSVC {built_with[0]}.{built_with[1]}, newer than the "
            f"Visual C++ runtime {redist.version} found: build the App with the Visual Studio "
            "that vswhere finds as the newest one with the C++ tools"
        )


def copy_app_runtime(redist: Redist, target: Path) -> None:
    """Copy the runtime DLLs the App imports from `redist` into `target`."""
    target.mkdir(parents=True, exist_ok=True)
    for name in APP_RUNTIME:
        shutil.copy2(redist.crt / name, target / name)
    logger.info("Visual C++ runtime %s: %s", redist.version, ", ".join(APP_RUNTIME))


def shipped_runtime(redist: Redist, *shipped: Path) -> set[str]:
    """The runtime DLLs found in the folders `shipped`, by their names without delvewheel's
    suffix."""
    found = {
        DELVEWHEEL_SUFFIX.sub("", p.name.lower())
        for folder in shipped
        for p in folder.rglob("*.dll")
    }
    return found & redist.runtime_names()


def check_named(texts: tuple[Path, ...], redist: Redist, *shipped: Path) -> None:
    """Fail unless each of `texts` names every runtime DLL found in the folders `shipped`."""
    shipping = shipped_runtime(redist, *shipped)
    for text in texts:
        missing = shipping - set(DLL_NAME.findall(text.read_text(encoding="utf-8-sig").lower()))
        if missing:
            raise SystemExit(
                f"{text.name} doesn't name {sorted(missing)}, which the installer ships"
            )


def check_notice(notice: Path, redist: Redist, *shipped: Path) -> None:
    """Fail unless `notice` names exactly the runtime DLLs found in the folders `shipped`."""
    shipping = shipped_runtime(redist, *shipped)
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
