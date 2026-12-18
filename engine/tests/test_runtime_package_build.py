"""The ncnn Runtime package's license, as scripts/build_runtime_packages.py derives it from
what the package bundles.

The script's licensing step runs here on planted folders laid out as the installed ncnn
wheel is, so that a DLL it can't map is tested without another wheel. CI builds the real
package with the same script, and test_realesrgan_ncnn.py checks what the Engine reports
of it.
"""

import importlib.util
import re
from pathlib import Path
from types import ModuleType

import pytest
from package_folders import manifest_errors

ENGINE = Path(__file__).resolve().parents[1]
MICROSOFT_VC_REDIST = ENGINE.parent / "app" / "assets" / "licenses" / "Microsoft-VC-Redist.txt"
NCNN_LICENSE = "site-packages/ncnn-1.0.0.dist-info/licenses/LICENSE.txt"


def build_script() -> ModuleType:
    spec = importlib.util.spec_from_file_location(
        "build_runtime_packages", ENGINE / "scripts" / "build_runtime_packages.py"
    )
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def installed_wheel(folder: Path, *dlls: str) -> Path:
    """A built package's folder holding ncnn's license file and the DLLs `dlls` in
    `ncnn.libs`, as delvewheel names them."""
    for path in [NCNN_LICENSE, "site-packages/ncnn/__init__.py"]:
        (folder / path).parent.mkdir(parents=True, exist_ok=True)
        (folder / path).write_text("text\n", encoding="utf-8")
    libs = folder / "site-packages" / "ncnn.libs"
    libs.mkdir()
    for dll in dlls:
        (libs / dll).write_bytes(b"MZ")
    return folder


def test_microsoft_s_dlls_add_its_terms_to_the_license(tmp_path: Path):
    folder = installed_wheel(
        tmp_path,
        "msvcp140-a4c2229bdc2a2a630acdc095b4d86008.dll",
        "vcomp140-f96f3a14d88d8846f31f3ab38a490304.dll",
    )

    manifest = build_script().manifest(folder, "1.0.0")

    assert manifest["license"] == {
        "id": "BSD-3-Clause AND BSD-2-Clause AND Zlib AND LicenseRef-Microsoft-VC-Redist",
        "files": [NCNN_LICENSE, "licenses/Microsoft-VC-Redist.txt"],
    }
    assert (folder / "licenses" / "Microsoft-VC-Redist.txt").read_bytes() == (
        MICROSOFT_VC_REDIST.read_bytes()
    )
    assert "licenses/Microsoft-VC-Redist.txt" in [f["path"] for f in manifest["files"]]
    assert not manifest_errors(manifest)


def test_without_bundled_dlls_the_license_is_ncnn_s_alone(tmp_path: Path):
    folder = installed_wheel(tmp_path)

    manifest = build_script().manifest(folder, "1.0.0")

    assert manifest["license"] == {
        "id": "BSD-3-Clause AND BSD-2-Clause AND Zlib",
        "files": [NCNN_LICENSE],
    }
    assert not (folder / "licenses").exists()
    assert not manifest_errors(manifest)


@pytest.mark.parametrize("dll", ["libomp-0123456789abcdef0123456789abcdef.dll", "vulkan-1.dll"])
def test_a_bundled_dll_with_no_known_license_fails_the_build_naming_it(tmp_path: Path, dll: str):
    folder = installed_wheel(tmp_path, "msvcp140-a4c2229bdc2a2a630acdc095b4d86008.dll", dll)

    with pytest.raises(SystemExit, match=re.escape(dll)):
        build_script().manifest(folder, "1.0.0")
