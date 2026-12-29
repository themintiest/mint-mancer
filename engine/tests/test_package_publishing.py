"""The publishing script: making a key, packing and signing a Package, and listing it.

It runs as a maintainer runs it, `uv run --script`, on a small made-up Package. The App's own
checks of what it writes are in the App's tests.
"""

import base64
import hashlib
import json
import os
import shutil
import subprocess
import zipfile
from pathlib import Path
from typing import Any

import pytest

SCRIPT = Path(__file__).parents[1] / "scripts" / "publish_packages.py"
PASSWORD = "a long enough password"  # noqa: S105
PACKAGE = "realesr-general-x4v3"

pytestmark = pytest.mark.skipif(shutil.which("uv") is None, reason="uv isn't on PATH")


def publish(*args: object, passwords: int = 1) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["uv", "run", "--quiet", "--script", SCRIPT, *map(str, args), "--password-stdin"],  # noqa: S607
        input=f"{PASSWORD}\n" * passwords,
        capture_output=True,
        text=True,
        encoding="utf-8",
        check=False,
    )


def succeed(*args: object, passwords: int = 1) -> str:
    result = publish(*args, passwords=passwords)
    assert result.returncode == 0, result.stderr
    return result.stdout


@pytest.fixture(scope="module")
def keys(tmp_path_factory: pytest.TempPathFactory) -> list[Path]:
    folder = tmp_path_factory.mktemp("keys")
    paths = [folder / "first.pem", folder / "second.pem"]
    for path in paths:
        succeed("new-key", "--out", path)
    return paths


@pytest.fixture
def packages(tmp_path: Path) -> Path:
    """A packages folder with one small Package, its license in two files."""
    folder = tmp_path / "packages" / PACKAGE / "1.0.0"
    folder.mkdir(parents=True)
    files = {"a.param": b"param", "a.bin": b"weights", "LICENSE": b"One.\n", "NOTICE": b"Two.\n"}
    for name, data in files.items():
        (folder / name).write_bytes(data)
    license_files = {"id": "BSD-3-Clause", "files": ["LICENSE", "NOTICE"]}
    manifest = {
        "format": 2,
        "id": PACKAGE,
        "kind": "model",
        "version": "1.0.0",
        "compatible_engine": {"min": "0.1.0"},
        "license": license_files,
        "files": [
            {"path": name, "sha256": hashlib.sha256(data).hexdigest()}
            for name, data in files.items()
        ],
        "models": [
            {
                "id": PACKAGE,
                "architecture": "srvgg",
                "native_scale": 4,
                "content_type": "photo",
                "license": license_files,
                "weights": {"ncnn": ["a.param", "a.bin"]},
            }
        ],
    }
    (folder / "package.json").write_text(json.dumps(manifest), encoding="utf-8")
    return tmp_path / "packages"


def pack(keys: list[Path], packages: Path, out: Path) -> subprocess.CompletedProcess[str]:
    where = ("--packages-dir", packages, "--out", out)
    return publish("pack", *with_keys(keys), "--package", PACKAGE, *where, passwords=len(keys))


def with_keys(keys: list[Path]) -> list[object]:
    return [argument for key in keys for argument in ("--key", key)]


def test_a_package_is_packed_signed_and_listed(
    keys: list[Path], packages: Path, tmp_path: Path
) -> None:
    out = tmp_path / "out"
    assert pack(keys, packages, out).returncode == 0

    file = out / f"{PACKAGE}-1.0.0.zip"
    installed = packages / PACKAGE / "1.0.0"
    with zipfile.ZipFile(file) as archive:
        names = {path.name for path in installed.iterdir()}
        assert set(archive.namelist()) == names | {"package.sig.json"}
        assert archive.read("package.json") == (installed / "package.json").read_bytes()

    where = ("--out", out, "--base-url", "https://example.invalid")
    succeed("catalog", *with_keys(keys), *where, passwords=2)
    signed: dict[str, Any] = json.loads((out / "catalog.json").read_text(encoding="utf-8"))
    assert len({signature["key_id"] for signature in signed["signatures"]}) == 2
    [entry] = json.loads(base64.b64decode(signed["catalog"]))["packages"]
    assert entry["file"] == {
        "url": f"https://example.invalid/{PACKAGE}-1.0.0/{file.name}",
        "size": file.stat().st_size,
        "sha256": hashlib.sha256(file.read_bytes()).hexdigest(),
    }
    assert entry["runtimes"] == ["ncnn"]
    assert entry["compatible_engine"] == {"min": "0.1.0"}
    assert entry["unpacked_size"] == sum(path.stat().st_size for path in installed.iterdir())
    texts = b"One.\nTwo.\n"
    assert entry["license"]["text"]["sha256"] == hashlib.sha256(texts).hexdigest()
    assert (out / f"{PACKAGE}-1.0.0.licenses.txt").read_bytes() == texts


def test_a_published_version_is_never_packed_again(
    keys: list[Path], packages: Path, tmp_path: Path
) -> None:
    out = tmp_path / "out"
    assert pack(keys[:1], packages, out).returncode == 0
    before = (out / f"{PACKAGE}-1.0.0.zip").read_bytes()

    result = pack(keys[:1], packages, out)

    assert result.returncode != 0
    assert "never changes" in result.stderr
    assert (out / f"{PACKAGE}-1.0.0.zip").read_bytes() == before


def test_a_package_without_a_signature_by_each_key_is_not_listed(
    keys: list[Path], packages: Path, tmp_path: Path
) -> None:
    """An App that trusts only the new key would refuse it after the whole download."""
    out = tmp_path / "out"
    assert pack(keys[:1], packages, out).returncode == 0

    result = publish("catalog", "--key", keys[1], "--out", out)

    assert result.returncode != 0
    assert f"{PACKAGE}-1.0.0.zip has no signature by" in result.stderr
    assert not (out / "catalog.json").exists()

    # As when the first key is lost, while every App still trusts it.
    succeed("catalog", "--key", keys[1], "--out", out, "--accept-other-keys")
    assert (out / "catalog.json").exists()


def test_packing_the_same_package_again_gives_the_same_file(
    keys: list[Path], packages: Path, tmp_path: Path
) -> None:
    """Whoever lost the published file can make it again, as the Catalog gives its checksum."""
    name = f"{PACKAGE}-1.0.0.zip"
    assert pack(keys[:1], packages, tmp_path / "first").returncode == 0
    for path in (packages / PACKAGE / "1.0.0").iterdir():
        os.utime(path, (1_000_000_000, 1_000_000_000))
    assert pack(keys[:1], packages, tmp_path / "second").returncode == 0

    first, second = (tmp_path / out / name for out in ("first", "second"))
    assert first.read_bytes() == second.read_bytes()
    with zipfile.ZipFile(first) as archive:
        # Nor does it say when it was packed.
        assert {info.date_time for info in archive.infolist()} == {(1980, 1, 1, 0, 0, 0)}


def test_a_file_that_differs_from_the_manifest_is_not_packed(
    keys: list[Path], packages: Path, tmp_path: Path
) -> None:
    (packages / PACKAGE / "1.0.0" / "a.bin").write_bytes(b"others!")

    result = pack(keys[:1], packages, tmp_path / "out")

    assert result.returncode != 0
    assert "a.bin doesn't match its checksum" in result.stderr
    assert not list((tmp_path / "out").glob("*.zip"))


def test_a_key_is_encrypted_and_never_made_in_the_repository(keys: list[Path]) -> None:
    assert b"BEGIN ENCRYPTED PRIVATE KEY" in keys[0].read_bytes()
    inside = SCRIPT.parent / "never-made.pem"

    result = publish("new-key", "--out", inside)

    assert result.returncode != 0
    assert "outside the repository" in result.stderr
    assert not inside.exists()


def test_a_key_is_never_overwritten(keys: list[Path]) -> None:
    before = keys[0].read_bytes()
    assert publish("new-key", "--out", keys[0]).returncode != 0
    assert keys[0].read_bytes() == before
