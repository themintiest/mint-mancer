"""Build what the installer ships besides the App, into installer/build/payload/:

- `python/`: a python-build-standalone CPython with the Engine and its locked dependencies
  installed by uv, installed next to the App as `engine/python/`;
- `packages/`: the ncnn Runtime package and the RealESRGAN_x4plus Model package with its
  ncnn weights only, pre-installed into `%LOCALAPPDATA%\\MintMancer\\packages\\`;
- `app/`: the Visual C++ runtime DLLs the App imports, from the newest Visual Studio with
  the C++ tools (the one that builds the App), installed next to mintmancer.exe.

Run it from engine/, in the Engine's development environment:

    uv run python ../installer/build_payload.py [--downloads <folder>]

The Packages are built by engine/scripts/build_runtime_packages.py and
engine/scripts/build_model_packages.py, as in CI. Python and its site-packages, and the
ncnn Runtime package's Python files, are precompiled with
`--invalidation-mode unchecked-hash`: the Engine never writes bytecode, and a timestamp
check would ignore `.pyc` files whose sources were copied with new times. The ncnn
Runtime package's manifest then lists its `.pyc` files too, with their SHA-256. Last, the
script starts the built Engine on the built Packages and upscales a small image on the CPU,
checks that the App's notice for the Visual C++ runtime names exactly the runtime DLLs
that ship outside Packages, and that the license's additional permission and the terms on
Setup's license page name every one that ships at all, and writes the notices for everything
else the bundled Python ships into its folder, as `third-party-notices.json`, failing when a
binary or a distribution there has none (python_notices.py). The App's release build must
exist: the runtime copied for it must be at least as new as the toolset that linked
mintmancer.exe.

Python is downloaded with a pinned SHA-256; `--downloads` names a folder to keep every
download in for the next run. A payload already built is built again.
"""

import argparse
import hashlib
import json
import logging
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import urllib.request  # noqa: TID251  # a build tool outside the Engine: downloads Python
from collections.abc import Iterator
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from jsonschema import Draft202012Validator
from PIL import Image
from python_notices import generate, read_build_licenses, write_notices
from vc_runtime import (
    APP_EXE,
    NOTICE,
    PERMISSION,
    TERMS,
    check_app_toolset,
    check_named,
    check_notice,
    copy_app_runtime,
    find_visual_studio,
    redist_of,
)

logger = logging.getLogger("build_payload")

INSTALLER = Path(__file__).resolve().parent
ENGINE = INSTALLER.parent / "engine"
DEFAULT_OUT = INSTALLER / "build" / "payload"
DEFAULT_DOWNLOADS = INSTALLER / "build" / "downloads"
PACKAGE_SCHEMA = INSTALLER.parent / "protocol" / "package.schema.json"
MODEL_PACKAGE = "realesrgan-x4plus"
MODEL = "RealESRGAN_x4plus"


@dataclass(frozen=True)
class Download:
    """A file downloaded as it is, with its pinned SHA-256."""

    url: str
    sha256: str

    @property
    def name(self) -> str:
        return self.url.rsplit("/", 1)[1].replace("%2B", "+")


# CPython 3.13 for the Engine, from python-build-standalone, without debug symbols. Its
# minor version must be the one engine/pyproject.toml requires.
PYTHON = Download(
    "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/"
    "cpython-3.13.18%2B20261215-x86_64-pc-windows-msvc-install_only_stripped.tar.gz",
    "8eeb270d51cc9cd544cb6c314719f170b251859b61016ec7915494d016ef5932",
)
# The full build of the same Python, for its `licenses` folder only: the license of each
# library linked into the Python that ships, which the install-only archive leaves out.
PYTHON_FULL_BUILD = Download(
    "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/"
    "cpython-3.13.18%2B20261215-x86_64-pc-windows-msvc-pgo-full.tar.zst",
    "3a46491073f9dfbd0174fc62cba52e0432e17becc531a5cb8e3502e9000540d8",
)
# What the Engine never uses: Tk and IDLE, turtle, pip and ensurepip (which install
# packages), TLS and SQLite (OpenSSL's and SQLite's DLLs and the modules that load them;
# hashlib falls back to CPython's built-in hashes), CPython's own test modules, and the
# headers and import libraries for building extensions. Paths relative to the Python folder.
LEFT_OUT = (
    "include",
    "libs",
    "Scripts",
    "tcl",
    "Lib/ensurepip",
    "Lib/idlelib",
    "Lib/tkinter",
    "Lib/turtle.py",
    "Lib/turtledemo",
    "DLLs/_tkinter.pyd",
    "DLLs/_ssl.pyd",
    "DLLs/_hashlib.pyd",
    "DLLs/libssl-3-x64.dll",
    "DLLs/libcrypto-3-x64.dll",
    "DLLs/_sqlite3.pyd",
    "DLLs/sqlite3.dll",
    "DLLs/tcl86t.dll",
    "DLLs/tk86t.dll",
)
LEFT_OUT_PATTERNS = (
    "Lib/site-packages/pip",
    "Lib/site-packages/pip-*.dist-info",
    "DLLs/_test*.pyd",
    "DLLs/_ctypes_test.pyd",
)


def uv() -> str:
    """The uv that runs this script (`uv run` sets UV), else the one on PATH."""
    found = os.environ.get("UV") or shutil.which("uv")
    if not found:
        raise SystemExit("uv not found: run this script with `uv run`")
    return found


def run(*command: str | Path, cwd: Path = ENGINE) -> str:
    """Run a fixed tool, failing on its failure; returns its stdout. Its stderr is shown."""
    return subprocess.run(  # noqa: S603  # fixed tools, with argument lists
        [str(part) for part in command], cwd=cwd, check=True, stdout=subprocess.PIPE, text=True
    ).stdout


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(source: Download, downloads: Path) -> Path:
    """The downloaded file, from `downloads` when it is there with the pinned checksum."""
    target = downloads / source.name
    if target.is_file() and sha256_of(target) == source.sha256:
        return target
    downloads.mkdir(parents=True, exist_ok=True)
    logger.info("Downloading %s", source.url)
    partial = target.with_name(target.name + ".partial")
    with (
        urllib.request.urlopen(source.url, timeout=60) as response,  # noqa: S310  # pinned https URL
        partial.open("wb") as file,
    ):
        shutil.copyfileobj(response, file)
    actual = sha256_of(partial)
    if actual != source.sha256:
        partial.unlink()
        raise SystemExit(f"{source.name}: SHA-256 {actual}, expected {source.sha256}")
    partial.replace(target)
    return target


def remove(path: Path) -> None:
    if path.is_dir():
        shutil.rmtree(path)
    else:
        path.unlink()


def install_python(archive: Path, target: Path) -> Path:
    """Extract Python into `target`; returns its python.exe."""
    with tempfile.TemporaryDirectory(dir=target.parent, prefix=".python-") as scratch:
        with tarfile.open(archive) as tar:
            tar.extractall(scratch, filter="data")
        (Path(scratch) / "python").replace(target)
    return target / "python.exe"


def prune(folder: Path) -> None:
    """Leave out of the Python in `folder` what the Engine never uses, including what
    installing put back, such as the dependencies' launchers in `Scripts`."""
    for name in LEFT_OUT:
        if (folder / name).exists():
            remove(folder / name)
    for pattern in LEFT_OUT_PATTERNS:
        for path in folder.glob(pattern):
            remove(path)


def install_engine(python: Path) -> None:
    """Install the Engine and the dependencies uv.lock pins for it, hashes checked. The
    Engine's wheel is built with the hatchling that uv.lock pins in the dev group, which this
    script runs in, never with one downloaded for the build."""
    requirements = run(
        uv(),
        "export",
        "--frozen",
        "--no-default-groups",
        "--no-emit-project",
        "--no-header",
        "--no-annotate",
        "--format",
        "requirements.txt",
    )
    with tempfile.TemporaryDirectory() as scratch:
        locked = Path(scratch) / "requirements.txt"
        locked.write_text(requirements, encoding="utf-8")
        install = (uv(), "pip", "install", "--python", python, "--no-compile-bytecode")
        run(*install, "--require-hashes", "--no-deps", "-r", locked)
        run(uv(), "build", "--wheel", "--no-build-isolation", "--offline", "--out-dir", scratch)
        (wheel,) = Path(scratch).glob("mintmancer_engine-*.whl")
        run(*install, "--no-deps", wheel)


def build_packages(packages: Path, downloads: Path) -> None:
    """The ncnn Runtime package, and the Model package with its ncnn weights only."""
    scripts = ENGINE / "scripts"
    common = ("--out", packages, "--downloads", downloads)
    run(sys.executable, scripts / "build_runtime_packages.py", *common)
    selection = ("--runtimes", "ncnn", "--package", MODEL_PACKAGE)
    run(sys.executable, scripts / "build_model_packages.py", *selection, *common)
    found = sorted(p.name for p in packages.iterdir())
    if found != ["ncnn", MODEL_PACKAGE]:
        raise SystemExit(f"Expected the ncnn and {MODEL_PACKAGE} Packages, built {found}")


def import_paths(packages: Path) -> Iterator[Path]:
    """The import-path folders of the Runtime packages in `packages`."""
    for manifest_file in sorted(packages.glob("*/*/package.json")):
        manifest = json.loads(manifest_file.read_text(encoding="utf-8"))
        if manifest["kind"] == "runtime":
            for folder in manifest["runtime"]["import_paths"]:
                yield manifest_file.parent / folder


def precompile(python: Path, *folders: Path) -> None:
    """Compile every Python file in `folders` with `python`, for the Engine to use as they
    are. In one process: on Windows, a worker that imports a module while another replaces
    its `.pyc` file makes the replacing fail."""
    subprocess.run(  # noqa: S603  # the built Python, fixed arguments
        [python, "-I", "-B", "-m", "compileall", "-q", "-f"]
        + ["--invalidation-mode", "unchecked-hash", *folders],
        check=True,
    )


def list_bytecode(packages: Path) -> None:
    """Add the `.pyc` files compiled into each Runtime package to its manifest, with their
    SHA-256, so that it still lists every file the Package holds. Fails on any other file
    the manifest doesn't list."""
    validator = Draft202012Validator(json.loads(PACKAGE_SCHEMA.read_text(encoding="utf-8")))
    for manifest_file in sorted(packages.glob("*/*/package.json")):
        manifest = json.loads(manifest_file.read_text(encoding="utf-8"))
        if manifest["kind"] != "runtime":
            continue
        folder = manifest_file.parent
        listed = {entry["path"] for entry in manifest["files"]}
        unlisted = sorted(
            p.relative_to(folder).as_posix()
            for p in folder.rglob("*")
            if p.is_file() and p != manifest_file and p.relative_to(folder).as_posix() not in listed
        )
        strays = [p for p in unlisted if not (p.endswith(".pyc") and "/__pycache__/" in p)]
        if strays:
            raise SystemExit(f"{folder.name}: files its manifest doesn't list: {strays}")
        manifest["files"] = sorted(
            [*manifest["files"], *({"path": p, "sha256": sha256_of(folder / p)} for p in unlisted)],
            key=lambda entry: entry["path"],
        )
        validator.validate(manifest)
        manifest_file.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")


def size_of(folder: Path) -> int:
    return sum(p.stat().st_size for p in folder.rglob("*") if p.is_file())


class Engine:
    """The built Engine, started as the App starts it, in its Python's folder."""

    def __init__(self, python: Path, packages: Path, scratch: Path) -> None:
        command = [str(python), "-I", "-m", "mintmancer_engine", "--packages-dir", str(packages)]
        for folder in import_paths(packages):
            command += ["--import-path", str(folder)]
        env = {
            k: v
            for k, v in os.environ.items()
            if k not in ("VK_ICD_FILENAMES", "VK_DRIVER_FILES", "NCNN_VULKAN_DRIVER")
            and not k.startswith("PYTHON")
        }
        # Its log goes there, not into the builder's own MintMancer folder.
        env["LOCALAPPDATA"] = str(scratch)
        self.process = subprocess.Popen(  # noqa: S603  # the built Engine, fixed arguments
            command,
            cwd=python.parent,
            env=env,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
            encoding="utf-8",
        )

    def request(self, message: dict[str, Any]) -> dict[str, Any]:
        """Send a request and return its response, skipping notifications."""
        assert self.process.stdin is not None and self.process.stdout is not None  # noqa: S101
        self.process.stdin.write(json.dumps(message) + "\n")
        self.process.stdin.flush()
        while line := self.process.stdout.readline():
            reply = json.loads(line)
            if reply.get("id") == message["id"]:
                return reply
        raise SystemExit(f"The built Engine exited with {self.process.wait()}")

    def close(self) -> None:
        if self.process.stdin is not None:
            self.process.stdin.close()
        self.process.wait(timeout=60)


# Fails unless the built Python hashes without OpenSSL and can't load what was left out.
LEFT_OUT_CHECK = """
import hashlib, importlib.util
assert hashlib.sha256(b"").hexdigest().startswith("e3b0c442"), "sha256"
for name in ("_ssl", "_hashlib", "_sqlite3"):
    assert importlib.util.find_spec(name) is None, name
"""


def check(python: Path, packages: Path) -> None:
    """Start the built Engine and upscale a small image with the Model on ncnn, on the CPU."""
    run(python, "-I", "-c", LEFT_OUT_CHECK)
    with tempfile.TemporaryDirectory() as scratch_name:
        scratch = Path(scratch_name)
        Image.new("RGB", (16, 12), (40, 160, 90)).save(scratch / "input.png")
        engine = Engine(python, packages, scratch)
        try:
            hello = engine.request({"jsonrpc": "2.0", "id": 1, "method": "engine.hello"})
            result = hello.get("result")
            if result is None:
                raise SystemExit(f"engine.hello failed: {hello}")
            problems = [p for p in result["packages"] if p["status"] != "ok"]
            problems += [r for r in result["runtimes"] if r["id"] == "ncnn" and "reason" in r]
            problems += [m for m in result["models"] if m["id"] == MODEL and "reason" in m]
            if problems or not any(m["id"] == MODEL for m in result["models"]):
                raise SystemExit(f"The built Engine can't use {MODEL} on ncnn: {result}")
            job = {
                "job_id": "payload-check",
                "task": "image_upscaling",
                "input_path": str(scratch / "input.png"),
                "output_path": str(scratch / "output.png"),
                "model": MODEL,
                "device": "cpu",
                "params": {"target_scale": 4},
            }
            ran = engine.request({"jsonrpc": "2.0", "id": 2, "method": "job.run", "params": job})
            if "result" not in ran:
                raise SystemExit(f"The built Engine's Job failed: {ran}")
        finally:
            engine.close()
        with Image.open(scratch / "output.png") as output:
            if output.size != (64, 48):
                raise SystemExit(f"The built Engine wrote a {output.size} image, not 64x48")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the payload folder")
    parser.add_argument(
        "--downloads",
        type=Path,
        default=DEFAULT_DOWNLOADS,
        help="a folder to keep downloads in, for the next run",
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")
    out: Path = args.out.resolve()
    downloads: Path = args.downloads.resolve()

    # First, since it fails without the App's release build or with the wrong Visual Studio.
    redist = redist_of(find_visual_studio())
    check_app_toolset(redist, APP_EXE)
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)
    python = install_python(fetch(PYTHON, downloads), out / "python")
    logger.info("Python %s", run(python, "-I", "-c", "import sys; print(sys.version)").strip())
    install_engine(python)
    prune(python.parent)
    packages = out / "packages"
    build_packages(packages, downloads)
    precompile(python, out / "python", *import_paths(packages))
    list_bytecode(packages)
    check(python, packages)
    copy_app_runtime(redist, out / "app")
    check_notice(NOTICE, redist, out / "app", out / "python")
    check_named((PERMISSION, *TERMS), redist, out)
    build_licenses = read_build_licenses(fetch(PYTHON_FULL_BUILD, downloads))
    notices = generate(python.parent, build_licenses, redist.runtime_names())
    write_notices(python.parent, notices)
    logger.info("Notices for the bundled Python: %s", ", ".join(n.name for n in notices))
    for part in ("python", "packages", "app"):
        logger.info("%s: %.1f MB", part, size_of(out / part) / 1e6)
    logger.info("Payload built in %s", out)


if __name__ == "__main__":
    main()
