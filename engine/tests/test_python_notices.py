"""The notices that installer/build_payload.py generates for everything the bundled Python
ships, and the check that fails the build when a shipped binary or distribution has none.

installer/python_notices.py runs here on a planted Python folder and a planted full build,
laid out as the real ones are. CI runs it on the real payload when it builds the installer.
"""

import importlib.util
import io
import json
import sys
import tarfile
from pathlib import Path
from types import ModuleType

import pytest
import zstandard

INSTALLER = Path(__file__).resolve().parents[2] / "installer"
SITE = "Lib/site-packages"
VC_RUNTIME = {"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"}
OPENBLAS = "numpy.libs/libscipy_openblas64_-4e39871015dc1470c682dc512497ee22.dll"
NUMPY_MSVCP = "numpy.libs/msvcp140-a4c2229bdc2a2a630acdc095b4d86008.dll"
BUILD_LICENSES = {
    "cpython": "PSF LICENSE AGREEMENT\n\nLicenses and Acknowledgements for Incorporated "
    "Software\n\nexpat and libmpdec acknowledgements\n",
    **{name: f"{name} license text\n" for name in ("bzip2", "expat", "libffi", "liblzma")},
    **{name: f"{name} license text\n" for name in ("mpdecimal", "zlib", "openssl-3")},
}


def python_notices() -> ModuleType:
    spec = importlib.util.spec_from_file_location("python_notices", INSTALLER / "python_notices.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def plant(folder: Path, path: str, content: str = "") -> None:
    (folder / path).parent.mkdir(parents=True, exist_ok=True)
    (folder / path).write_text(content or path, encoding="utf-8")


def distribution(
    python: Path, name: str, version: str, licenses: dict[str, str], files: list[str]
) -> None:
    """Install a distribution named `name` into site-packages, with the license files
    `licenses` (by their path under `licenses/`) and the files `files`."""
    dist_info = f"{SITE}/{name.replace('-', '_')}-{version}.dist-info"
    metadata = [f"Metadata-Version: 2.4\nName: {name}\nVersion: {version}"]
    metadata += [f"License-File: {path}" for path in licenses]
    plant(python, f"{dist_info}/METADATA", "\n".join(metadata) + "\n\nA description.\n")
    for path, text in licenses.items():
        plant(python, f"{dist_info}/licenses/{path}", text)
    for path in files:
        plant(python, f"{SITE}/{path}")
    record = [f"{path},sha256=x,1" for path in files] + [f"{dist_info[len(SITE) + 1 :]}/RECORD,,"]
    plant(python, f"{dist_info}/RECORD", "\n".join(record) + "\n")


def planted_python(folder: Path) -> Path:
    """A bundled Python as build_payload.py leaves it: every binary of Python's own in the
    table, the Engine, and a numpy with a DLL that delvewheel bundled."""
    module = python_notices()
    python = folder / "python"
    for path in module.PYTHON_BINARIES:
        plant(python, path)
    plant(python, "LICENSE.txt", "This build's LICENSE.txt\n")
    plant(python, "Lib/os.py")
    distribution(python, "mintmancer-engine", "0.1.0", {}, ["mintmancer_engine/__init__.py"])
    distribution(
        python,
        "numpy",
        "2.5.5",
        {
            "LICENSE.txt": (
                "numpy license\n\nName: OpenBLAS\nFiles: numpy.libs\\libscipy_openblas*.dll\n"
            ),
            "numpy/fft/pocketfft/LICENSE.md": "pocketfft license\n",
        },
        [
            "numpy/__init__.py",
            "numpy/_core/_multiarray_umath.cp313-win_amd64.pyd",
            OPENBLAS,
            NUMPY_MSVCP,
        ],
    )
    return python


def generated(python: Path) -> dict[str, str]:
    module = python_notices()
    return {n.name: n.text for n in module.generate(python, BUILD_LICENSES, VC_RUNTIME)}


def test_every_binary_and_distribution_gets_a_notice(tmp_path: Path) -> None:
    module = python_notices()
    python = planted_python(tmp_path)
    notices = module.generate(python, BUILD_LICENSES, VC_RUNTIME)
    names = [n.name for n in notices]
    # Python first, then the libraries linked into its binaries, then the distributions.
    # The Engine has none: the App's own license covers it. The Visual C++ runtime has none
    # either: the App's notice for it covers every copy.
    assert names == ["Python", "bzip2", "Expat", "libffi", "mpdecimal", "XZ Utils (liblzma)"] + [
        "zlib",
        "numpy",
    ]
    texts = {n.name: n.text for n in notices}
    assert texts["Python"].startswith("This build's LICENSE.txt\n")
    assert "Licenses and Acknowledgements for Incorporated Software" in texts["Python"]
    assert "PSF LICENSE AGREEMENT" not in texts["Python"]
    assert texts["libffi"] == "libffi license text\n"
    # Each of a distribution's license files, under its path.
    assert "----- LICENSE.txt -----\n\nnumpy license" in texts["numpy"]
    assert "----- numpy/fft/pocketfft/LICENSE.md -----\n\npocketfft license" in texts["numpy"]


def test_only_the_libraries_of_binaries_that_ship_get_a_notice(tmp_path: Path) -> None:
    module = python_notices()
    python = planted_python(tmp_path)
    (python / "DLLs/libffi-8.dll").unlink()
    table = {k: v for k, v in module.PYTHON_BINARIES.items() if k != "DLLs/libffi-8.dll"}
    module.PYTHON_BINARIES = table
    notices = module.generate(python, BUILD_LICENSES, VC_RUNTIME)
    assert "libffi" not in [n.name for n in notices]
    # OpenSSL's license is in the full build, but no binary that ships links OpenSSL.
    assert not any("openssl" in n.text for n in notices)


def test_a_binary_of_pythons_own_that_isnt_in_the_table_fails(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    plant(python, "DLLs/_ssl.pyd")
    with pytest.raises(SystemExit, match=r"DLLs/_ssl\.pyd is not in PYTHON_BINARIES"):
        generated(python)


def test_a_binary_in_the_table_that_doesnt_ship_fails(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    (python / "DLLs/_decimal.pyd").unlink()
    with pytest.raises(SystemExit, match=r"DLLs/_decimal\.pyd is in PYTHON_BINARIES but doesn't"):
        generated(python)


def test_a_binary_in_site_packages_that_no_distribution_owns_fails(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    plant(python, f"{SITE}/stray/stray.pyd")
    with pytest.raises(SystemExit, match=r"stray/stray\.pyd belongs to no installed distribution"):
        generated(python)


def test_a_bundled_dll_that_no_files_line_names_fails(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    distribution(
        python,
        "pillow",
        "13.0.0",
        {"LICENSE": "Pillow license\nFiles: pillow.libs/libjpeg*.dll\n"},
        [
            "PIL/_imaging.cp313-win_amd64.pyd",
            "pillow.libs/libpng16-0123456789abcdef0123456789abcdef.dll",
        ],
    )
    with pytest.raises(
        SystemExit, match=r"pillow\.libs/libpng16-.*, bundled by pillow, is named by no"
    ):
        generated(python)


def test_a_bundled_visual_cpp_runtime_dll_needs_no_files_line(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    # numpy's bundled msvcp140 is named by no Files: line, and needs none.
    assert "numpy" in generated(python)


def test_a_distribution_without_a_license_file_fails(tmp_path: Path) -> None:
    python = planted_python(tmp_path)
    distribution(python, "Pillow", "13.0.0", {}, ["PIL/_imaging.cp313-win_amd64.pyd"])
    with pytest.raises(SystemExit, match="Pillow names no license file in its METADATA"):
        generated(python)


def test_a_library_without_a_license_in_the_full_build_fails(tmp_path: Path) -> None:
    module = python_notices()
    python = planted_python(tmp_path)
    licenses = {k: v for k, v in BUILD_LICENSES.items() if k != "mpdecimal"}
    with pytest.raises(SystemExit, match="The full build has no license for mpdecimal"):
        module.generate(python, licenses, VC_RUNTIME)


def test_the_notices_are_written_into_pythons_folder(tmp_path: Path) -> None:
    module = python_notices()
    python = planted_python(tmp_path)
    module.write_notices(python, [module.Notice("Python", "PSF – ©\n")])
    written = json.loads((python / "third-party-notices.json").read_text(encoding="utf-8"))
    assert written == {"notices": [{"name": "Python", "text": "PSF – ©\n"}]}


def test_the_full_builds_licenses_are_read_from_its_licenses_folder(tmp_path: Path) -> None:
    module = python_notices()
    tar_bytes = io.BytesIO()
    with tarfile.open(fileobj=tar_bytes, mode="w") as tar:
        for name, text in [
            ("python/licenses/LICENSE.libffi.txt", "libffi license"),
            ("python/licenses/LICENSE.zlib.txt", "zlib license"),
            ("python/install/LICENSE.txt", "not a library's license"),
        ]:
            data = text.encode()
            member = tarfile.TarInfo(name)
            member.size = len(data)
            tar.addfile(member, io.BytesIO(data))
    archive = tmp_path / "full.tar.zst"
    archive.write_bytes(zstandard.ZstdCompressor().compress(tar_bytes.getvalue()))
    assert module.read_build_licenses(archive) == {
        "libffi": "libffi license",
        "zlib": "zlib license",
    }
