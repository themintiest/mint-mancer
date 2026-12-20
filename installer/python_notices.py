"""The App's notices for everything the bundled Python ships, generated from the built
payload into `third-party-notices.json` in Python's folder, where About reads them.

Each notice is a name and a text:

- `Python`: the license file that ships with this Python build, followed by the
  "Licenses and Acknowledgements for Incorporated Software" section of CPython's license;
- one for each library linked into a binary of Python's own, with its text from the
  `licenses` folder of python-build-standalone's full build of the same release;
- one for each installed distribution, with the license files its METADATA names (which,
  for numpy and Pillow, hold the licenses of the native libraries their wheels bundle).

Generating them also checks that every binary (`.exe`, `.dll`, `.pyd`) the bundled Python
ships has a notice, and fails the build otherwise:

- a binary of Python's own must be in PYTHON_BINARIES, which says what covers it, and every
  binary that table names must ship;
- a binary in site-packages must belong to a distribution, by its RECORD, whose license
  files are its notice. A DLL that delvewheel bundled into a wheel's `<name>.libs` folder
  must also be named by a `Files:` line of that distribution's license files, unless it is
  a file of the Visual C++ runtime;
- every distribution must name at least one license file, except the Engine, which the
  App's own license covers.

The Visual C++ runtime DLLs get no notice here: the App's notice for the runtime covers
every copy (vc_runtime.py checks that it names them).
"""

import csv
import email
import fnmatch
import json
import re
import tarfile
from dataclasses import dataclass
from pathlib import Path

import zstandard

NOTICES_FILE = "third-party-notices.json"
SITE_PACKAGES = "Lib/site-packages"
BINARY_SUFFIXES = (".exe", ".dll", ".pyd")
# The Engine's distribution, which the App's own license covers.
ENGINE_DISTRIBUTION = "mintmancer-engine"
# What covers a binary besides the notices generated here.
VC_RUNTIME = "the App's notice for the Visual C++ runtime"
PYTHON = "python"
# The libraries linked into Python's own binaries, by the name of their license file in
# python-build-standalone's `licenses` folder (`LICENSE.<name>.txt`), with the name About
# shows.
LIBRARIES = {
    "bzip2": "bzip2",
    "expat": "Expat",
    "libffi": "libffi",
    "liblzma": "XZ Utils (liblzma)",
    "mpdecimal": "mpdecimal",
    "zlib": "zlib",
}
# Every binary of Python's own that ships, by its path in Python's folder, with what covers
# it: Python's license, and the license of each library linked into it. A binary that isn't
# here fails the build: find what it links (its imports, and what CPython builds into it on
# Windows) before adding it.
PYTHON_BINARIES: dict[str, tuple[str, ...]] = {
    "python.exe": (PYTHON,),
    "pythonw.exe": (PYTHON,),
    "python3.dll": (PYTHON,),
    # Has the zlib module built in.
    "python313.dll": (PYTHON, "zlib"),
    "vcruntime140.dll": (VC_RUNTIME,),
    "vcruntime140_1.dll": (VC_RUNTIME,),
    "DLLs/_asyncio.pyd": (PYTHON,),
    "DLLs/_bz2.pyd": (PYTHON, "bzip2"),
    # Links libffi-8.dll, which ships as a binary of its own.
    "DLLs/_ctypes.pyd": (PYTHON,),
    "DLLs/_decimal.pyd": (PYTHON, "mpdecimal"),
    # Uses expat through pyexpat.
    "DLLs/_elementtree.pyd": (PYTHON,),
    "DLLs/_lzma.pyd": (PYTHON, "liblzma"),
    "DLLs/_multiprocessing.pyd": (PYTHON,),
    "DLLs/_overlapped.pyd": (PYTHON,),
    "DLLs/_queue.pyd": (PYTHON,),
    "DLLs/_socket.pyd": (PYTHON,),
    "DLLs/_uuid.pyd": (PYTHON,),
    "DLLs/_wmi.pyd": (PYTHON,),
    "DLLs/_zoneinfo.pyd": (PYTHON,),
    "DLLs/libffi-8.dll": ("libffi",),
    "DLLs/pyexpat.pyd": (PYTHON, "expat"),
    "DLLs/select.pyd": (PYTHON,),
    "DLLs/unicodedata.pyd": (PYTHON,),
    "DLLs/winsound.pyd": (PYTHON,),
    "DLLs/zlib1.dll": ("zlib",),
    "Lib/venv/scripts/nt/venvlauncher.exe": (PYTHON,),
    "Lib/venv/scripts/nt/venvwlauncher.exe": (PYTHON,),
}
INCORPORATED = "Licenses and Acknowledgements for Incorporated Software"
BUILD_LICENSE = re.compile(r"^python/licenses/LICENSE\.(?P<name>[^/]+)\.txt$")
# delvewheel's suffix on the DLLs it bundles into a wheel.
DELVEWHEEL_SUFFIX = re.compile(r"-[0-9a-f]{32}(?=\.dll$)")
FILES_LINE = re.compile(r"^Files:\s*(?P<patterns>.+)$", re.MULTILINE)


@dataclass(frozen=True)
class Notice:
    """One entry of About's Third-party licenses page."""

    name: str
    text: str


def read_build_licenses(archive: Path) -> dict[str, str]:
    """The license texts in the `python/licenses` folder of python-build-standalone's full
    build `archive` (a `.tar.zst`), by library name."""
    licenses: dict[str, str] = {}
    with (
        archive.open("rb") as file,
        zstandard.ZstdDecompressor().stream_reader(file) as stream,
        tarfile.open(fileobj=stream, mode="r|") as tar,
    ):
        for member in tar:
            match = BUILD_LICENSE.match(member.name)
            if match and member.isfile():
                extracted = tar.extractfile(member)
                assert extracted is not None  # noqa: S101  # a regular file
                licenses[match["name"]] = extracted.read().decode("utf-8")
    if not licenses:
        raise SystemExit(f"{archive.name} has no python/licenses/ folder")
    return licenses


def normalized(name: str) -> str:
    """A distribution name as PEP 503 normalizes it."""
    return re.sub(r"[-_.]+", "-", name).lower()


def python_notice(python: Path, build_licenses: dict[str, str]) -> Notice:
    """Python's notice: its build's own license file, then CPython's acknowledgements of
    the software incorporated into it."""
    cpython = build_licenses.get("cpython", "")
    start = cpython.find(INCORPORATED)
    if start < 0:
        raise SystemExit(f"CPython's license in the full build has no '{INCORPORATED}'")
    shipped = (python / "LICENSE.txt").read_text(encoding="utf-8")
    return Notice("Python", f"{shipped.rstrip()}\n\n\n{cpython[start:].rstrip()}\n")


def binaries(folder: Path) -> list[str]:
    """Every binary in `folder`, by its path there, with forward slashes."""
    return sorted(
        p.relative_to(folder).as_posix()
        for p in folder.rglob("*")
        if p.is_file() and p.suffix.lower() in BINARY_SUFFIXES
    )


@dataclass(frozen=True)
class Distribution:
    """An installed distribution: its name, its license files' texts and its files."""

    name: str
    licenses: tuple[tuple[str, str], ...]
    files: frozenset[str]

    def notice(self) -> Notice:
        if len(self.licenses) == 1:
            return Notice(self.name, self.licenses[0][1])
        text = "\n\n".join(f"----- {path} -----\n\n{body.rstrip()}" for path, body in self.licenses)
        return Notice(self.name, text + "\n")


def read_distribution(dist_info: Path) -> Distribution:
    metadata = email.message_from_string((dist_info / "METADATA").read_text(encoding="utf-8"))
    name = metadata["Name"]
    licenses = tuple(
        (path, (dist_info / "licenses" / path).read_text(encoding="utf-8"))
        for path in metadata.get_all("License-File") or []
    )
    with (dist_info / "RECORD").open(encoding="utf-8", newline="") as record:
        files = frozenset(row[0] for row in csv.reader(record) if row)
    return Distribution(name, licenses, files)


def bundled_dll_covered(path: str, distribution: Distribution, vc_runtime: set[str]) -> bool:
    """Whether the DLL that delvewheel bundled at `path` (in site-packages) is a file of the
    Visual C++ runtime or is named by a `Files:` line of the distribution's licenses."""
    if DELVEWHEEL_SUFFIX.sub("", Path(path).name.lower()) in vc_runtime:
        return True
    for _, text in distribution.licenses:
        for line in FILES_LINE.finditer(text):
            for pattern in line["patterns"].split(","):
                if fnmatch.fnmatch(path, pattern.strip().replace("\\", "/")):
                    return True
    return False


def generate(python: Path, build_licenses: dict[str, str], vc_runtime: set[str]) -> list[Notice]:
    """The notices for everything in the bundled Python folder `python`. Fails when a binary
    or a distribution there has none. `vc_runtime` names the Visual C++ runtime's DLLs."""
    problems: list[str] = []
    covers: set[str] = set()
    shipped = binaries(python)
    own = [p for p in shipped if not p.startswith(f"{SITE_PACKAGES}/")]
    for path in own:
        if path in PYTHON_BINARIES:
            covers.update(PYTHON_BINARIES[path])
        else:
            problems.append(f"{path} is not in PYTHON_BINARIES")
    problems += [
        f"{p} is in PYTHON_BINARIES but doesn't ship" for p in PYTHON_BINARIES if p not in own
    ]

    site_packages = python / SITE_PACKAGES
    distributions = [read_distribution(d) for d in sorted(site_packages.glob("*.dist-info"))]
    for path in (p.removeprefix(f"{SITE_PACKAGES}/") for p in shipped if p not in own):
        owners = [d for d in distributions if path in d.files]
        if not owners:
            problems.append(f"{SITE_PACKAGES}/{path} belongs to no installed distribution")
        elif path.split("/", 1)[0].endswith(".libs") and not any(
            bundled_dll_covered(path, d, vc_runtime) for d in owners
        ):
            problems.append(
                f"{SITE_PACKAGES}/{path}, bundled by {owners[0].name}, is named by no "
                "'Files:' line of its license files"
            )
    for distribution in distributions:
        if normalized(distribution.name) != ENGINE_DISTRIBUTION and not distribution.licenses:
            problems.append(f"{distribution.name} names no license file in its METADATA")
    missing = [name for name in covers & LIBRARIES.keys() if name not in build_licenses]
    problems += [f"The full build has no license for {name}" for name in sorted(missing)]
    if problems:
        raise SystemExit("Shipped without a notice:\n  " + "\n  ".join(problems))

    return [
        python_notice(python, build_licenses),
        *(
            Notice(shown, build_licenses[name])
            for name, shown in sorted(LIBRARIES.items(), key=lambda item: item[1].lower())
            if name in covers
        ),
        *sorted(
            (d.notice() for d in distributions if normalized(d.name) != ENGINE_DISTRIBUTION),
            key=lambda notice: notice.name.lower(),
        ),
    ]


def write_notices(python: Path, notices: list[Notice]) -> None:
    """Write `notices` into the bundled Python folder `python`, as About reads them."""
    entries = [{"name": n.name, "text": n.text} for n in notices]
    (python / NOTICES_FILE).write_text(
        json.dumps({"notices": entries}, ensure_ascii=False, indent=1) + "\n", encoding="utf-8"
    )
