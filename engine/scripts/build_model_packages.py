"""Build Model packages, by default the development ones into engine/.dev-packages/.

They hold RealESRGAN_x4plus (Real-ESRGAN), with weights for PyTorch and for ncnn,
realesr-general-x4v3 (SRVGGNetCompact), with weights for ncnn, and 4xNomos8k_span_otf_medium
(SPAN), with weights for PyTorch. A developer tool, never imported by the Engine. It
downloads each Model's weights and license, checks each file against its pinned SHA-256, and
installs them as Model packages in the production format, ready for
`--packages-dir .dev-packages`:

    uv run python scripts/build_model_packages.py
    uv run python scripts/build_model_packages.py --runtimes ncnn --out <packages folder>

`--runtimes` keeps only the weights of the Runtimes named; a Package left with no weights
isn't built. `--package` builds only the Package named, and can be given again. A file
already in place with the right checksum isn't downloaded again, and `--downloads` names a
folder to keep every download in, under its checksum, for the next run. Each manifest is
checked against protocol/package.schema.json before it is written.
"""

import argparse
import hashlib
import json
import logging
import shutil
import tempfile
import urllib.request
import zipfile
from dataclasses import dataclass, replace
from pathlib import Path

from jsonschema import Draft202012Validator
from srvgg_ncnn_weights import convert

logger = logging.getLogger("build_model_packages")

ENGINE = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ENGINE / ".dev-packages"
PACKAGE_SCHEMA = ENGINE.parent / "protocol" / "package.schema.json"
RUNTIMES = ("torch", "ncnn")


@dataclass(frozen=True)
class Download:
    """A file downloaded as it is, with its pinned SHA-256."""

    url: str
    sha256: str


@dataclass(frozen=True)
class FromZip:
    """A file extracted from a downloaded zip. The zip and the file each have a pinned
    SHA-256."""

    zip: Download
    member: str
    sha256: str


@dataclass(frozen=True)
class NcnnFromSrvgg:
    """One of the two ncnn weights files made from a downloaded SRVGGNetCompact checkpoint.
    The checkpoint and the file made each have a pinned SHA-256."""

    checkpoint: Download
    # ".param" or ".bin".
    suffix: str
    sha256: str


type Source = Download | FromZip | NcnnFromSrvgg


@dataclass(frozen=True)
class ModelPackage:
    """A Model package: its one Model, and where each of its files comes from."""

    id: str
    version: str
    # The oldest Engine version that can run its Model, not the one it is built with: Setup
    # can leave a Package of a later App with the Engine of the one before.
    min_engine: str
    license_id: str
    # Path in the Package -> where it comes from: the license and every weights file.
    files: dict[str, Source]
    # The Model's entry in the manifest, without its weights.
    model: dict[str, object]
    # Runtime id -> the paths of its weights files, in order of preference.
    weights: dict[str, list[str]]


# Real-ESRGAN's v0.2.5.0 release of its ncnn build (BSD-3-Clause, as Real-ESRGAN).
REAL_ESRGAN_NCNN_ZIP = Download(
    "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/"
    "realesrgan-ncnn-vulkan-20220424-windows.zip",
    "abc02804e17982a3be33675e4d471e91ea374e65b70167abc09e31acb412802d",
)

# Real-ESRGAN's small model for general photos (BSD-3-Clause, as Real-ESRGAN).
REALESR_GENERAL_X4V3 = Download(
    "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.2.5.0/realesr-general-x4v3.pth",
    "8dc7edb9ac80ccdc30c3a5dca6616509367f05fbc184ad95b731f05bece96292",
)

PACKAGES = [
    ModelPackage(
        id="realesrgan-x4plus",
        version="2.0.0",
        min_engine="0.1.0",
        license_id="BSD-3-Clause",
        files={
            "RealESRGAN_x4plus.pth": Download(
                "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
                "4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1",
            ),
            "realesrgan-x4plus.param": FromZip(
                REAL_ESRGAN_NCNN_ZIP,
                "models/realesrgan-x4plus.param",
                "35330ececcea33b6c397a72548e788d5d53becee4734c50b7fada36e89f10a86",
            ),
            "realesrgan-x4plus.bin": FromZip(
                REAL_ESRGAN_NCNN_ZIP,
                "models/realesrgan-x4plus.bin",
                "713ee713b0353afaa27976f0563a64a5043bd70b9bd8936c2e26e25ebcdbcddf",
            ),
            "LICENSE.txt": Download(
                "https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE",
                "4a699ec4863d96a91fc265948a0c90033f7e8735d515524dcf3444736406e0c2",
            ),
        },
        model={
            "id": "RealESRGAN_x4plus",
            "architecture": "realesrgan",
            "native_scale": 4,
            "content_type": "photo",
            "license": {"id": "BSD-3-Clause", "files": ["LICENSE.txt"]},
        },
        weights={
            "torch": ["RealESRGAN_x4plus.pth"],
            "ncnn": ["realesrgan-x4plus.param", "realesrgan-x4plus.bin"],
        },
    ),
    ModelPackage(
        id="realesr-general-x4v3",
        version="1.0.0",
        min_engine="0.2.0",
        license_id="BSD-3-Clause",
        files={
            "realesr-general-x4v3.param": NcnnFromSrvgg(
                REALESR_GENERAL_X4V3,
                ".param",
                "117436338553c3b353eae0648d4e969d0821a291cd5f7fe9675a7c7c38ac9207",
            ),
            "realesr-general-x4v3.bin": NcnnFromSrvgg(
                REALESR_GENERAL_X4V3,
                ".bin",
                "bfdfaebf0b26be9442faa30b8cec617fe04a808ae2aa3616ece85b92d81ae0ce",
            ),
            "LICENSE.txt": Download(
                "https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE",
                "4a699ec4863d96a91fc265948a0c90033f7e8735d515524dcf3444736406e0c2",
            ),
        },
        model={
            "id": "realesr-general-x4v3",
            "architecture": "srvgg",
            "native_scale": 4,
            "content_type": "photo",
            "license": {"id": "BSD-3-Clause", "files": ["LICENSE.txt"]},
        },
        weights={"ncnn": ["realesr-general-x4v3.param", "realesr-general-x4v3.bin"]},
    ),
    # By Philip Hofmann (Phhofm), released under CC BY 4.0 on 2023-12-09; listed on
    # OpenModelDB as 4x-Nomos8k-span-otf-medium. The author publishes it on Google Drive
    # only, with no license file, so the license file is Creative Commons' own text of it.
    ModelPackage(
        id="span-nomos8k-otf-medium",
        version="2.0.0",
        min_engine="0.1.0",
        license_id="CC-BY-4.0",
        files={
            "4xNomos8k_span_otf_medium.pth": Download(
                "https://drive.usercontent.google.com/download"
                "?id=1M1bgiMOuOoZkArB-JkKoZiDNoHlpar2X&export=download",
                "c1a4395b6d34ffa86b1c6e8a443d32ccaba7a53fabf600f7c17d804cc8156b46",
            ),
            "LICENSE.txt": Download(
                "https://raw.githubusercontent.com/creativecommons/cc-legal-tools-data/"
                "b40ad648826d12d38207b111d66a708bfa6c5ce4/docs/licenses/by/4.0/legalcode.txt",
                "9ba9550ad48438d0836ddab3da480b3b69ffa0aac7b7878b5a0039e7ab429411",
            ),
        },
        model={
            "id": "4xNomos8k_span_otf_medium",
            "architecture": "span",
            "native_scale": 4,
            "content_type": "photo",
            "license": {"id": "CC-BY-4.0", "files": ["LICENSE.txt"]},
        },
        weights={"torch": ["4xNomos8k_span_otf_medium.pth"]},
    ),
]


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def check(path: Path, name: str, expected_sha256: str) -> None:
    found = sha256_of(path)
    if found != expected_sha256:
        raise SystemExit(f"{name}: SHA-256 {found}, expected {expected_sha256}")


def download(source: Download, target: Path) -> None:
    """Download `source` to `target`, checked against its checksum."""
    logger.info("Downloading %s", source.url)
    with tempfile.TemporaryDirectory(dir=target.parent) as scratch:
        partial = Path(scratch) / target.name
        with urllib.request.urlopen(source.url, timeout=60) as response, partial.open("wb") as file:
            shutil.copyfileobj(response, file)
        check(partial, target.name, source.sha256)
        partial.replace(target)


class Downloads:
    """Every file downloaded, each at most once, kept in `folder` under its checksum."""

    def __init__(self, folder: Path) -> None:
        self._folder = folder

    def path(self, source: Download) -> Path:
        target = self._folder / source.sha256
        if target.is_file() and sha256_of(target) == source.sha256:
            logger.info("%s is already downloaded", source.url.rsplit("/", 1)[-1])
        else:
            download(source, target)
        return target


def fetch(source: Source, target: Path, downloads: Downloads) -> None:
    """Put the file from `source` at `target`, checked, unless it is already in place."""
    if target.is_file() and sha256_of(target) == source.sha256:
        logger.info("%s is already in place", target.name)
        return
    match source:
        case Download():
            shutil.copyfile(downloads.path(source), target)
        case FromZip(zip=archive, member=member):
            with (
                zipfile.ZipFile(downloads.path(archive)) as opened,
                tempfile.TemporaryDirectory(dir=target.parent) as scratch,
            ):
                partial = Path(scratch) / target.name
                with opened.open(member) as data, partial.open("wb") as file:
                    shutil.copyfileobj(data, file)
                check(partial, target.name, source.sha256)
                partial.replace(target)
        case NcnnFromSrvgg(checkpoint=checkpoint, suffix=suffix):
            param, weights = convert(downloads.path(checkpoint))
            with tempfile.TemporaryDirectory(dir=target.parent) as scratch:
                partial = Path(scratch) / target.name
                partial.write_bytes(param if suffix == ".param" else weights)
                check(partial, target.name, source.sha256)
                partial.replace(target)


def for_runtimes(package: ModelPackage, runtimes: list[str]) -> ModelPackage | None:
    """`package` with the weights of `runtimes` only, or None when it has none of them."""
    weights = {runtime: paths for runtime, paths in package.weights.items() if runtime in runtimes}
    if not weights:
        return None
    left_out = {path for runtime, paths in package.weights.items() for path in paths} - {
        path for paths in weights.values() for path in paths
    }
    files = {path: source for path, source in package.files.items() if path not in left_out}
    return replace(package, files=files, weights=weights)


def manifest(package: ModelPackage) -> dict[str, object]:
    return {
        "format": 2,
        "id": package.id,
        "kind": "model",
        "version": package.version,
        "compatible_engine": {"min": package.min_engine},
        "license": {"id": package.license_id, "files": ["LICENSE.txt"]},
        "files": [
            {"path": path, "sha256": source.sha256} for path, source in package.files.items()
        ],
        "models": [{**package.model, "weights": package.weights}],
    }


def install(
    package: ModelPackage,
    packages_folder: Path,
    validator: Draft202012Validator,
    downloads: Downloads,
) -> None:
    contents = manifest(package)
    validator.validate(contents)
    folder = packages_folder / package.id / package.version
    folder.mkdir(parents=True, exist_ok=True)
    for path, source in package.files.items():
        fetch(source, folder / path, downloads)
    (folder / "package.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")
    logger.info("Installed %s %s in %s", package.id, package.version, packages_folder)


def runtime_list(text: str) -> list[str]:
    """`--runtimes`: Runtime ids, comma-separated."""
    runtimes = [runtime.strip() for runtime in text.split(",") if runtime.strip()]
    if not runtimes or set(runtimes) - set(RUNTIMES):
        raise argparse.ArgumentTypeError(f"choose from {', '.join(RUNTIMES)}")
    return runtimes


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the packages folder")
    parser.add_argument(
        "--runtimes",
        type=runtime_list,
        default=list(RUNTIMES),
        help=f"Runtimes to include weights for, comma-separated (default: {','.join(RUNTIMES)})",
    )
    parser.add_argument(
        "--package",
        action="append",
        choices=[package.id for package in PACKAGES],
        help="build only this Package; can be given more than once (default: all)",
    )
    parser.add_argument(
        "--downloads", type=Path, help="a folder to keep downloads in, for the next run"
    )
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    schema = json.loads(PACKAGE_SCHEMA.read_text(encoding="utf-8"))
    validator = Draft202012Validator(schema)
    args.out.mkdir(parents=True, exist_ok=True)
    # Downloads go to a folder of their own, never into the packages folder, where the
    # Engine would take any folder for a Package.
    with tempfile.TemporaryDirectory() as scratch:
        folder = args.downloads or Path(scratch)
        folder.mkdir(parents=True, exist_ok=True)
        downloads = Downloads(folder)
        for package in PACKAGES:
            if args.package and package.id not in args.package:
                continue
            selected = for_runtimes(package, args.runtimes)
            if selected is None:
                logger.info("Skipping %s: it has no weights for %s", package.id, args.runtimes)
            else:
                install(selected, args.out, validator, downloads)


if __name__ == "__main__":
    main()
