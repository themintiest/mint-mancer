"""Build the development Model packages into engine/.dev-packages/.

They hold RealESRGAN_x4plus (Real-ESRGAN) and 4xNomos8k_span_otf_medium (SPAN). A developer
tool, never imported by the Engine. It downloads each Model's weights and license, checks
each file against its pinned SHA-256, and installs them as Model packages in the production
format, ready for `--packages-dir .dev-packages`:

    uv run python scripts/build_dev_model_package.py

A file already in place with the right checksum isn't downloaded again. The manifest is
checked against protocol/package.schema.json before it is written.
"""

import argparse
import hashlib
import json
import logging
import shutil
import tempfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path

from jsonschema import Draft202012Validator

from mintmancer_engine import __version__

logger = logging.getLogger("build_dev_model_package")

ENGINE = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ENGINE / ".dev-packages"
PACKAGE_SCHEMA = ENGINE.parent / "protocol" / "package.schema.json"


@dataclass(frozen=True)
class ModelPackage:
    """A development Model package: where its files come from, and its one Model."""

    id: str
    version: str
    license_id: str
    # Served path -> (where it comes from, its pinned SHA-256).
    files: dict[str, tuple[str, str]]
    model: dict[str, object]


PACKAGES = [
    ModelPackage(
        id="realesrgan-x4plus",
        version="1.0.0",
        license_id="BSD-3-Clause",
        files={
            "RealESRGAN_x4plus.pth": (
                "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
                "4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1",
            ),
            "LICENSE.txt": (
                "https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE",
                "4a699ec4863d96a91fc265948a0c90033f7e8735d515524dcf3444736406e0c2",
            ),
        },
        model={
            "id": "RealESRGAN_x4plus",
            "architecture": "realesrgan",
            "runtime": "torch",
            "native_scale": 4,
            "content_type": "photo",
            "license": {"id": "BSD-3-Clause", "files": ["LICENSE.txt"]},
            "weights": "RealESRGAN_x4plus.pth",
        },
    ),
    # By Philip Hofmann (Phhofm), released under CC BY 4.0 on 2023-12-09; listed on
    # OpenModelDB as 4x-Nomos8k-span-otf-medium. The author publishes it on Google Drive
    # only, with no license file, so the license file is Creative Commons' own text of it.
    ModelPackage(
        id="span-nomos8k-otf-medium",
        version="1.0.0",
        license_id="CC-BY-4.0",
        files={
            "4xNomos8k_span_otf_medium.pth": (
                "https://drive.usercontent.google.com/download"
                "?id=1M1bgiMOuOoZkArB-JkKoZiDNoHlpar2X&export=download",
                "c1a4395b6d34ffa86b1c6e8a443d32ccaba7a53fabf600f7c17d804cc8156b46",
            ),
            "LICENSE.txt": (
                "https://raw.githubusercontent.com/creativecommons/cc-legal-tools-data/"
                "b40ad648826d12d38207b111d66a708bfa6c5ce4/docs/licenses/by/4.0/legalcode.txt",
                "9ba9550ad48438d0836ddab3da480b3b69ffa0aac7b7878b5a0039e7ab429411",
            ),
        },
        model={
            "id": "4xNomos8k_span_otf_medium",
            "architecture": "span",
            "runtime": "torch",
            "native_scale": 4,
            "content_type": "photo",
            "license": {"id": "CC-BY-4.0", "files": ["LICENSE.txt"]},
            "weights": "4xNomos8k_span_otf_medium.pth",
        },
    ),
]


def sha256_of(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        while chunk := file.read(1 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def fetch(url: str, expected_sha256: str, target: Path) -> None:
    """Download `url` to `target`, unless it is already there, and check its checksum."""
    if target.is_file() and sha256_of(target) == expected_sha256:
        logger.info("%s is already in place", target.name)
        return
    logger.info("Downloading %s", url)
    with tempfile.TemporaryDirectory(dir=target.parent) as scratch:
        partial = Path(scratch) / target.name
        with urllib.request.urlopen(url, timeout=60) as response, partial.open("wb") as file:
            shutil.copyfileobj(response, file)
        found = sha256_of(partial)
        if found != expected_sha256:
            raise SystemExit(f"{target.name}: SHA-256 {found}, expected {expected_sha256}")
        partial.replace(target)


def manifest(package: ModelPackage) -> dict[str, object]:
    return {
        "format": 1,
        "id": package.id,
        "kind": "model",
        "version": package.version,
        "compatible_engine": {"min": __version__},
        "license": {"id": package.license_id, "files": ["LICENSE.txt"]},
        "files": [{"path": path, "sha256": sha256} for path, (_, sha256) in package.files.items()],
        "models": [package.model],
    }


def install(package: ModelPackage, packages_folder: Path, validator: Draft202012Validator) -> None:
    contents = manifest(package)
    validator.validate(contents)
    folder = packages_folder / package.id / package.version
    folder.mkdir(parents=True, exist_ok=True)
    for path, (url, sha256) in package.files.items():
        fetch(url, sha256, folder / path)
    (folder / "package.json").write_text(json.dumps(contents, indent=2) + "\n", encoding="utf-8")
    logger.info("Installed %s %s in %s", package.id, package.version, packages_folder)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the packages folder")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    schema = json.loads(PACKAGE_SCHEMA.read_text(encoding="utf-8"))
    validator = Draft202012Validator(schema)
    for package in PACKAGES:
        install(package, args.out, validator)


if __name__ == "__main__":
    main()
