"""The Visual C++ runtime that installer/build_payload.py ships next to mintmancer.exe, the
check that the App's notice names exactly the runtime DLLs shipped outside Packages, and the
check that the license's additional permission and Setup's terms name every one shipped.

installer/vc_runtime.py runs here on a planted Visual Studio folder and a planted payload,
laid out as the real ones are. CI runs it on the runner's Visual Studio when it builds the
installer.
"""

import importlib.util
import sys
from pathlib import Path
from types import ModuleType

import pytest

INSTALLER = Path(__file__).resolve().parents[2] / "installer"
VERSION = "14.52.37029"
CRT = ("msvcp140.dll", "msvcp140_1.dll", "vcruntime140.dll", "vcruntime140_1.dll", "concrt140.dll")
OPENMP = ("vcomp140.dll",)
NUMPY_MSVCP = "python/Lib/site-packages/numpy.libs/msvcp140-a4c2229bdc2a2a630acdc095b4d86008.dll"
NCNN_LIBS = "packages/ncnn/1.0/site-packages/ncnn.libs"
NCNN = (
    f"{NCNN_LIBS}/msvcp140-a4c2229bdc2a2a630acdc095b4d86008.dll",
    f"{NCNN_LIBS}/vcomp140-f96f3a14d88d8846f31f3ab38a490304.dll",
)


def vc_runtime() -> ModuleType:
    spec = importlib.util.spec_from_file_location("vc_runtime", INSTALLER / "vc_runtime.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def planted(folder: Path, *paths: str) -> Path:
    for path in paths:
        (folder / path).parent.mkdir(parents=True, exist_ok=True)
        (folder / path).write_bytes(path.encode())
    return folder


def visual_studio(folder: Path) -> Path:
    """A Visual Studio folder whose default redistributable is VERSION."""
    x64 = f"VC/Redist/MSVC/{VERSION}/x64"
    planted(
        folder,
        *(f"{x64}/Microsoft.VC145.CRT/{name}" for name in CRT),
        *(f"{x64}/Microsoft.VC145.OpenMP/{name}" for name in OPENMP),
        f"VC/Redist/MSVC/{VERSION}/debug_nonredist/x64/Microsoft.VC145.DebugCRT/msvcp140d.dll",
    )
    version = folder / "VC/Auxiliary/Build/Microsoft.VCRedistVersion.default.txt"
    version.parent.mkdir(parents=True)
    version.write_text(f"{VERSION}\n", encoding="utf-8")
    return folder


def payload(folder: Path, *extra: str) -> Path:
    """A payload as build_payload.py lays it out, with the App's runtime copied into app/."""
    module = vc_runtime()
    redist = module.redist_of(visual_studio(folder / "vs"))
    module.copy_app_runtime(redist, folder / "payload" / "app")
    return planted(
        folder / "payload",
        "python/python313.dll",
        "python/vcruntime140.dll",
        "python/vcruntime140_1.dll",
        NUMPY_MSVCP,
        "python/Lib/site-packages/numpy.libs/libscipy_openblas64_-4e39871015dc1470c682dc512497ee22.dll",
        *extra,
    )


def test_the_app_runtime_is_copied_from_the_default_redistributable(tmp_path: Path) -> None:
    module = vc_runtime()
    vs = visual_studio(tmp_path / "vs")
    module.copy_app_runtime(module.redist_of(vs), tmp_path / "app")
    copied = sorted(p.name for p in (tmp_path / "app").iterdir())
    assert copied == ["msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"]
    crt = vs / f"VC/Redist/MSVC/{VERSION}/x64/Microsoft.VC145.CRT"
    for name in copied:
        assert (tmp_path / "app" / name).read_bytes() == (crt / name).read_bytes()


def test_the_notice_names_what_ships_outside_packages(tmp_path: Path) -> None:
    module = vc_runtime()
    out = payload(tmp_path)
    redist = module.redist_of(tmp_path / "vs")
    module.check_notice(module.NOTICE, redist, out / "app", out / "python")


def test_a_runtime_dll_the_notice_doesnt_name_fails(tmp_path: Path) -> None:
    module = vc_runtime()
    out = payload(
        tmp_path, "python/Lib/site-packages/x.libs/vcomp140-f96f3a14d88d8846f31f3ab38a490304.dll"
    )
    redist = module.redist_of(tmp_path / "vs")
    with pytest.raises(SystemExit, match=r"ships \['msvcp140.dll', 'vcomp140.dll', 'vcruntime140"):
        module.check_notice(module.NOTICE, redist, out / "app", out / "python")


def test_a_named_dll_that_doesnt_ship_fails(tmp_path: Path) -> None:
    module = vc_runtime()
    out = payload(tmp_path)
    redist = module.redist_of(tmp_path / "vs")
    notice = tmp_path / "notice.txt"
    notice.write_text(
        module.NOTICE.read_text(encoding="utf-8") + "\nconcrt140.dll\n", encoding="utf-8"
    )
    with pytest.raises(SystemExit, match=r"names \['concrt140.dll', 'msvcp140.dll'"):
        module.check_notice(notice, redist, out / "app", out / "python")


def test_the_permission_and_the_terms_name_every_dll_that_ships(tmp_path: Path) -> None:
    module = vc_runtime()
    out = payload(tmp_path, *NCNN)
    module.check_named((module.PERMISSION, *module.TERMS), module.redist_of(tmp_path / "vs"), out)


@pytest.mark.parametrize("which", [0, 1, 2], ids=["permission", "english", "vietnamese"])
def test_a_shipped_dll_that_a_text_doesnt_name_fails(tmp_path: Path, which: int) -> None:
    """In a Package too, and by its name without delvewheel's suffix."""
    module = vc_runtime()
    out = payload(tmp_path, *NCNN)
    texts = [module.PERMISSION, *module.TERMS]
    lacking = tmp_path / texts[which].name
    text = texts[which].read_text(encoding="utf-8-sig")
    lacking.write_text(text.replace("vcomp140.dll", ""), encoding="utf-8")
    texts[which] = lacking
    with pytest.raises(SystemExit, match=rf"{lacking.name} doesn't name \['vcomp140.dll'\]"):
        module.check_named(tuple(texts), module.redist_of(tmp_path / "vs"), out)


def linked_by(path: Path, major: int, minor: int) -> Path:
    """A Windows executable whose PE optional header names linker version major.minor."""
    header = bytearray(0x40 + 4 + 20 + 4)
    header[:2] = b"MZ"
    header[0x3C:0x40] = (0x40).to_bytes(4, "little")
    header[0x40:0x44] = b"PE\0\0"
    header[0x40 + 24 : 0x40 + 26] = (0x20B).to_bytes(2, "little")
    header[0x40 + 26] = major
    header[0x40 + 27] = minor
    path.write_bytes(bytes(header))
    return path


@pytest.mark.parametrize(("major", "minor"), [(14, 44), (14, 52)])
def test_a_runtime_as_new_as_the_apps_toolset_is_taken(
    tmp_path: Path, major: int, minor: int
) -> None:
    module = vc_runtime()
    redist = module.redist_of(visual_studio(tmp_path / "vs"))
    module.check_app_toolset(redist, linked_by(tmp_path / "mintmancer.exe", major, minor))


def test_a_runtime_older_than_the_apps_toolset_fails(tmp_path: Path) -> None:
    module = vc_runtime()
    redist = module.redist_of(visual_studio(tmp_path / "vs"))
    with pytest.raises(
        SystemExit, match=r"linked by MSVC 14\.53, newer than the Visual C\+\+ runtime 14\.52"
    ):
        module.check_app_toolset(redist, linked_by(tmp_path / "mintmancer.exe", 14, 53))


def test_a_missing_app_build_fails(tmp_path: Path) -> None:
    module = vc_runtime()
    redist = module.redist_of(visual_studio(tmp_path / "vs"))
    with pytest.raises(SystemExit, match="flutter build windows --release"):
        module.check_app_toolset(redist, tmp_path / "mintmancer.exe")
