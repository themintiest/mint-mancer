"""Build the ncnn Runtime package, by default the development one into engine/.dev-packages/.

A developer tool, never imported by the Engine; CI uses it, and so will the installer's
build. It installs the ncnn wheel that uv.lock pins in the `ncnn` dependency group, with
the wheel's SHA-256 checked and without the wheel's declared dependencies (`requests`,
`tqdm`, `portalocker`, which `import ncnn` never loads). It removes the wheel's `model_zoo`
and `utils` folders, the only code in it that downloads anything, so no network code
reaches the Engine's import path. The Package's license is ncnn's, plus the license of
each DLL the wheel bundles (Microsoft's Visual C++ runtime, put there by delvewheel), with
its text in the Package's `licenses` folder; a DLL with no known license fails the build.
The result is a Runtime package in the production format, whose import path is its
`site-packages` folder:

    uv run python scripts/build_runtime_packages.py
    uv run python scripts/build_runtime_packages.py --out <packages folder> --downloads <folder>

uv downloads the wheel; `--downloads` names a folder to keep it in (uv's cache) for the
next run. The manifest is checked against protocol/package.schema.json before it is
written. A Package already built is built again.
"""

import argparse
import hashlib
import json
import logging
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from jsonschema import Draft202012Validator

logger = logging.getLogger("build_runtime_packages")

ENGINE = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ENGINE / ".dev-packages"
PACKAGE_SCHEMA = ENGINE.parent / "protocol" / "package.schema.json"

PACKAGE_ID = "ncnn"
RUNTIME_ID = "ncnn"
# The oldest Engine version that can use it, not the one it is built with: Setup can leave a
# Package of a later App with the Engine of the one before.
MIN_ENGINE = "0.1.0"
# The wheel's own license file: ncnn's BSD-3-Clause, with its third-party parts under the
# BSD-2-Clause and zlib licenses.
NCNN_LICENSE_ID = "BSD-3-Clause AND BSD-2-Clause AND Zlib"
MICROSOFT_VC_REDIST = "LicenseRef-Microsoft-VC-Redist"
# The license of each DLL the wheel bundles (delvewheel puts them in `ncnn.libs`), by its
# name without delvewheel's `-<hash>` suffix. A DLL missing here fails the build.
BUNDLED_DLL_LICENSES = {
    "msvcp140.dll": MICROSOFT_VC_REDIST,
    "vcomp140.dll": MICROSOFT_VC_REDIST,
    "vcruntime140.dll": MICROSOFT_VC_REDIST,
    "vcruntime140_1.dll": MICROSOFT_VC_REDIST,
}
# The text of each license a bundled DLL is under, copied into the Package's `licenses`
# folder. Microsoft's is the App's own entry for the same runtime, so the two stay one text.
LICENSE_TEXTS = {
    MICROSOFT_VC_REDIST: ENGINE.parent / "app" / "assets" / "licenses" / "Microsoft-VC-Redist.txt",
}
DELVEWHEEL_SUFFIX = re.compile(r"-[0-9a-f]{32}(?=\.dll$)", re.IGNORECASE)
# The folders of the `ncnn` Python package that download things, and aren't installed.
LEFT_OUT = ("model_zoo", "utils")
# Files of the wheel's metadata that list or record its installation, which no longer
# matches once folders are left out.
INSTALL_RECORDS = ("RECORD", "INSTALLER", "REQUESTED")


def uv() -> str:
    """The uv that runs this script (`uv run` sets UV), else the one on PATH."""
    found = os.environ.get("UV") or shutil.which("uv")
    if not found:
        raise SystemExit("uv not found: run this script with `uv run`")
    return found


def pinned_requirement() -> tuple[str, str]:
    """The ncnn requirement pinned in uv.lock, with its hashes, and its version."""
    exported = subprocess.run(  # noqa: S603  # uv, with a fixed argument list
        [
            uv(),
            "export",
            "--frozen",
            "--only-group",
            "ncnn",
            "--no-emit-project",
            "--no-header",
            "--no-annotate",
            "--format",
            "requirements.txt",
        ],
        cwd=ENGINE,
        capture_output=True,
        text=True,
        check=True,
    ).stdout
    # Each requirement is one line, continued with backslashes over its hashes.
    requirements = exported.replace("\\\n", " ").splitlines()
    line = next((r for r in requirements if r.startswith(f"{PACKAGE_ID}==")), None)
    if line is None or "--hash=sha256:" not in line:
        raise SystemExit("uv.lock pins no ncnn with hashes: uv add --group ncnn ncnn==<version>")
    version = line.split()[0].removeprefix(f"{PACKAGE_ID}==")
    return line, version


def install_wheel(requirement: str, target: Path, downloads: Path | None) -> None:
    """Install `requirement` into `target`, its hashes checked, without its dependencies."""
    with tempfile.TemporaryDirectory() as scratch:
        requirements = Path(scratch) / "requirements.txt"
        requirements.write_text(requirement + "\n", encoding="utf-8")
        command = [
            uv(),
            "pip",
            "install",
            "--no-deps",
            "--require-hashes",
            "--no-compile-bytecode",
            "--python",
            sys.executable,
            "--target",
            str(target),
            "-r",
            str(requirements),
        ]
        if downloads is not None:
            command += ["--cache-dir", str(downloads / "uv-cache")]
        subprocess.run(command, cwd=ENGINE, check=True)  # noqa: S603  # uv, fixed arguments


def strip(site_packages: Path) -> None:
    """Leave out the folders that download things, bytecode, and what records the
    installation."""
    for name in LEFT_OUT:
        shutil.rmtree(site_packages / PACKAGE_ID / name)
    # uv's lock file for the target folder.
    (site_packages / ".lock").unlink(missing_ok=True)
    for cache in list(site_packages.rglob("__pycache__")):
        shutil.rmtree(cache)
    for metadata in site_packages.glob(f"{PACKAGE_ID}-*.dist-info"):
        for name in INSTALL_RECORDS:
            (metadata / name).unlink(missing_ok=True)


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def bundled_dll_licenses(folder: Path) -> list[str]:
    """The licenses of the DLLs in `folder`, in BUNDLED_DLL_LICENSES's order, each once.
    Fails on a DLL it can't map, naming it."""
    found: set[str] = set()
    for dll in sorted(folder.rglob("*.dll")):
        license_id = BUNDLED_DLL_LICENSES.get(DELVEWHEEL_SUFFIX.sub("", dll.name).lower())
        if license_id is None:
            raise SystemExit(
                f"No license known for {dll.name}, bundled in the ncnn wheel: "
                "add it to BUNDLED_DLL_LICENSES"
            )
        found.add(license_id)
    return [i for i in dict.fromkeys(BUNDLED_DLL_LICENSES.values()) if i in found]


def package_license(folder: Path) -> dict[str, object]:
    """The Package's license: ncnn's own, and the license of each DLL the wheel bundles,
    whose text it copies into `folder/licenses`."""
    site_packages = folder / "site-packages"
    files = sorted(
        p.relative_to(folder).as_posix()
        for p in site_packages.glob(f"{PACKAGE_ID}-*.dist-info/licenses/*")
        if p.is_file()
    )
    if not files:
        raise SystemExit("The ncnn wheel has no license file")
    ids = [NCNN_LICENSE_ID]
    for license_id in bundled_dll_licenses(site_packages):
        text = LICENSE_TEXTS[license_id]
        copy = folder / "licenses" / text.name
        copy.parent.mkdir(exist_ok=True)
        shutil.copyfile(text, copy)
        ids.append(license_id)
        files.append(copy.relative_to(folder).as_posix())
    return {"id": " AND ".join(ids), "files": files}


def manifest(folder: Path, version: str) -> dict[str, object]:
    """The manifest of the Package built in `folder`, whose license files it adds there."""
    license_ = package_license(folder)
    files = sorted(p for p in folder.rglob("*") if p.is_file())
    return {
        "format": 2,
        "id": PACKAGE_ID,
        "kind": "runtime",
        "version": version,
        "compatible_engine": {"min": MIN_ENGINE},
        "license": license_,
        "files": [
            {"path": p.relative_to(folder).as_posix(), "sha256": sha256_of(p)} for p in files
        ],
        "runtime": {"id": RUNTIME_ID, "import_paths": ["site-packages"]},
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the packages folder")
    parser.add_argument(
        "--downloads", type=Path, help="a folder to keep downloads in, for the next run"
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    requirement, version = pinned_requirement()
    validator = Draft202012Validator(json.loads(PACKAGE_SCHEMA.read_text(encoding="utf-8")))
    args.out.mkdir(parents=True, exist_ok=True)
    # Built in a temporary folder beside the packages folder, on the same drive so that it
    # can be moved into place, never inside it, where the Engine would take a half-built
    # folder for a Package.
    with tempfile.TemporaryDirectory(dir=args.out.resolve().parent, prefix=".build-") as scratch:
        built = Path(scratch) / version
        install_wheel(requirement, built / "site-packages", args.downloads)
        strip(built / "site-packages")
        contents = manifest(built, version)
        validator.validate(contents)
        (built / "package.json").write_text(json.dumps(contents, indent=2) + "\n", "utf-8")
        target = args.out / PACKAGE_ID / version
        if target.exists():
            shutil.rmtree(target)
        target.parent.mkdir(parents=True, exist_ok=True)
        built.replace(target)
    logger.info("Installed %s %s in %s", PACKAGE_ID, version, args.out)


if __name__ == "__main__":
    main()
