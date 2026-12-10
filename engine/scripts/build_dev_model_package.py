"""Build the development Model package for RealESRGAN_x4plus into engine/.dev-packages/.

A developer tool, never imported by the Engine. It downloads the Model's weights and license
from the Real-ESRGAN project, checks each against its pinned SHA-256, and installs them as a
Model package in the production format, ready for `--packages-dir .dev-packages`:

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
from pathlib import Path

from jsonschema import Draft202012Validator

from mintmancer_engine import __version__

logger = logging.getLogger("build_dev_model_package")

ENGINE = Path(__file__).resolve().parents[1]
DEFAULT_OUT = ENGINE / ".dev-packages"
PACKAGE_SCHEMA = ENGINE.parent / "protocol" / "package.schema.json"

PACKAGE_ID = "realesrgan-x4plus"
PACKAGE_VERSION = "1.0.0"
LICENSE_ID = "BSD-3-Clause"

# Served path -> (where it comes from, its pinned SHA-256).
FILES: dict[str, tuple[str, str]] = {
    "RealESRGAN_x4plus.pth": (
        "https://github.com/xinntao/Real-ESRGAN/releases/download/v0.1.0/RealESRGAN_x4plus.pth",
        "4fa0d38905f75ac06eb49a7951b426670021be3018265fd191d2125df9d682f1",
    ),
    "LICENSE.txt": (
        "https://raw.githubusercontent.com/xinntao/Real-ESRGAN/v0.3.0/LICENSE",
        "4a699ec4863d96a91fc265948a0c90033f7e8735d515524dcf3444736406e0c2",
    ),
}

MODEL = {
    "id": "RealESRGAN_x4plus",
    "architecture": "realesrgan",
    "runtime": "torch",
    "native_scale": 4,
    "content_type": "photo",
    "license": {"id": LICENSE_ID, "files": ["LICENSE.txt"]},
    "weights": "RealESRGAN_x4plus.pth",
}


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


def manifest() -> dict[str, object]:
    return {
        "format": 1,
        "id": PACKAGE_ID,
        "kind": "model",
        "version": PACKAGE_VERSION,
        "compatible_engine": {"min": __version__},
        "license": {"id": LICENSE_ID, "files": ["LICENSE.txt"]},
        "files": [{"path": path, "sha256": sha256} for path, (_, sha256) in FILES.items()],
        "models": [MODEL],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help="the packages folder")
    args = parser.parse_args()
    logging.basicConfig(level=logging.INFO, format="%(message)s")

    package = manifest()
    schema = json.loads(PACKAGE_SCHEMA.read_text(encoding="utf-8"))
    Draft202012Validator(schema).validate(package)

    folder: Path = args.out / PACKAGE_ID / PACKAGE_VERSION
    folder.mkdir(parents=True, exist_ok=True)
    for path, (url, sha256) in FILES.items():
        fetch(url, sha256, folder / path)
    (folder / "package.json").write_text(json.dumps(package, indent=2) + "\n", encoding="utf-8")
    logger.info("Installed %s %s in %s", PACKAGE_ID, PACKAGE_VERSION, args.out)


if __name__ == "__main__":
    main()
