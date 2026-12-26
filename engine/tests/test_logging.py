"""The Engine's log, seen as the App and a bug report see it: files in its log folder."""

import ctypes
import os
import shutil
from collections.abc import Callable, Iterator
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from fake_hardware import GPU_UUID, physical_device, probe_output
from test_job_run import HELLO, job_run, run_job, write_image

from mintmancer_engine import __version__

type StartEngine = Callable[..., EngineProcess]

MAX_BYTES = 5 * 1024 * 1024


def stop(engine: EngineProcess) -> None:
    """Close stdin, so the Engine finishes its log and exits."""
    exit_code, _ = engine.close()
    assert exit_code == 0


def test_the_engine_logs_to_its_log_folder(engine: EngineProcess):
    assert_valid(engine.request(HELLO), "EngineHelloResponse")
    stop(engine)

    assert sorted(p.name for p in engine.log_folder.iterdir()) == ["engine.log"]
    log = engine.log()
    assert f"Engine {__version__} started" in log
    assert "Engine stopped" in log


def test_a_crash_s_traceback_is_logged_but_not_sent_to_the_app(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(fail="boom")
    write_image(tmp_path / "input.png", 8, 8)

    _, response = run_job(engine, job_run(tmp_path))
    stop(engine)

    assert response["error"]["data"] == {"code": "internal", "params": {}}
    assert "Traceback" not in str(response)
    log = engine.log()
    assert "Traceback (most recent call last)" in log
    assert "RuntimeError: the fake upscaler was told to fail: boom" in log


def test_what_native_code_writes_to_stderr_is_logged(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    engine = start_engine_with_fake(stderr="CUDA warning from a native library")
    write_image(tmp_path / "input.png", 8, 8)

    run_job(engine, job_run(tmp_path))
    stop(engine)

    assert "CUDA warning from a native library" in engine.log()


def test_log_lines_never_contain_the_home_folder(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # The Job's files are in the home folder, and both the traceback and the native
    # library name paths there, in another case and with forward slashes.
    home = tmp_path
    engine = start_engine_with_fake(
        env={"USERPROFILE": str(home), "HOME": str(home)},
        fail=f"could not read {home / 'holiday.png'}",
        stderr=f"native library loaded from {home.as_posix().upper()}/lib.dll",
    )
    write_image(home / "input.png", 8, 8)

    run_job(engine, job_run(home))
    stop(engine)

    log = engine.log()
    assert "Traceback" in log
    assert str(home).lower() not in log.lower()
    assert home.as_posix().lower() not in log.lower()
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "native library loaded from ~/lib.dll" in log


def test_the_lines_about_a_job_its_gpu_and_its_tiles_never_contain_the_home_folder(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # The Job's files are in the home folder, and it runs on a GPU and on the CPU.
    home = tmp_path
    engine = start_engine_with_fake(
        env={"USERPROFILE": str(home), "HOME": str(home)},
        vulkan_probe=probe_output(home, physical_device()),
    )
    write_image(home / "input.png", 300, 300)

    for request_id, device in enumerate([GPU_UUID, "cpu"], start=1):
        _, response = run_job(engine, job_run(home, request_id, device=device))
        assert_valid(response, "JobRunResponse")
    stop(engine)

    log = engine.log()
    assert f"GPU {GPU_UUID}: AMD Radeon RX 6800 (discrete), driver " in log
    assert log.count("Runtime fake") == 2
    assert log.count("Tiled: ") == 2
    assert str(home).lower() not in log.lower()
    assert home.as_posix().lower() not in log.lower()


def windows_short_form(folder: Path) -> str | None:
    """The short form (8.3 names) Windows gives `folder`, or None if the call fails."""
    get_short_path_name = ctypes.windll.kernel32.GetShortPathNameW
    size = get_short_path_name(str(folder), None, 0)
    buffer = ctypes.create_unicode_buffer(size)
    length = get_short_path_name(str(folder), buffer, size)
    return buffer.value if 0 < length < size else None


def test_log_lines_never_contain_the_home_folder_s_short_form(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # Windows also names the home folder by its short form, for example when %TEMP% is
    # set to it, and so do the tracebacks and native libraries that name a file there.
    home = tmp_path / "Home Of Test User"
    home.mkdir()
    short_form = windows_short_form(home)
    if short_form is None or short_form.lower() == str(home).lower():
        pytest.skip("Windows gives the folder no short form")
    short_home = Path(short_form)
    engine = start_engine_with_fake(
        env={"USERPROFILE": str(home), "HOME": str(home)},
        fail=f"could not read {short_home / 'holiday.png'}",
        stderr=f"native library loaded from {short_home.as_posix().upper()}/lib.dll",
    )
    write_image(home / "input.png", 8, 8)

    run_job(engine, job_run(home))
    stop(engine)

    log = engine.log()
    assert "Traceback" in log
    for spelling in (home, short_home):
        assert str(spelling).lower() not in log.lower()
        assert spelling.as_posix().lower() not in log.lower()
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "native library loaded from ~/lib.dll" in log


def test_log_lines_never_contain_the_home_folder_s_long_form_when_it_is_given_short(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # %USERPROFILE% can be set to the home folder's short form, while the Job's files,
    # tracebacks and native libraries still name it by its long form.
    home = tmp_path / "Home Of Test User"
    home.mkdir()
    short_form = windows_short_form(home)
    if short_form is None or short_form.lower() == str(home).lower():
        pytest.skip("Windows gives the folder no short form")
    short_home = Path(short_form)
    engine = start_engine_with_fake(
        env={"USERPROFILE": short_form, "HOME": short_form},
        fail=f"could not read {home / 'holiday.png'}",
        stderr=f"native library loaded from {home.as_posix().upper()}/lib.dll",
    )
    write_image(home / "input.png", 8, 8)

    run_job(engine, job_run(home))
    stop(engine)

    log = engine.log()
    assert "Traceback" in log
    for spelling in (home, short_home):
        assert str(spelling).lower() not in log.lower()
        assert spelling.as_posix().lower() not in log.lower()
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "native library loaded from ~/lib.dll" in log


def through_the_share(path: Path) -> Path:
    """`path`, on a drive of this machine, through the drive's administrative share:
    ``C:\\Users`` is ``\\\\localhost\\C$\\Users``. Skips the test when it isn't shared."""
    share = Path(f"\\\\localhost\\{path.drive[0]}$\\")
    if not share.is_dir():
        pytest.skip(f"{path.drive} isn't shared on this machine")
    return share / path.relative_to(path.anchor)


def with_the_path_limit_prefix(path: Path) -> str:
    """`path` with the ``\\\\?\\`` prefix, which is ``\\\\?\\UNC\\`` on a share."""
    text = str(path)
    return f"\\\\?\\UNC\\{text[2:]}" if text.startswith("\\\\") else f"\\\\?\\{text}"


@pytest.mark.parametrize("slash", ["\\", "/"], ids=["backslashes", "forward slashes"])
@pytest.mark.parametrize("on_a_share", [False, True], ids=["on a drive", "on a share"])
def test_log_lines_never_contain_the_home_folder_given_with_the_path_limit_prefix(
    start_engine_with_fake: StartEngine, tmp_path: Path, on_a_share: bool, slash: str
):
    # %USERPROFILE% can carry the \\?\ prefix, which lifts Windows' path limit.
    home = tmp_path / "Home Of Test User"
    home.mkdir()
    if on_a_share:
        home = through_the_share(home)
    short_form = windows_short_form(home)
    if short_form is None or short_form.lower() == str(home).lower():
        pytest.skip("Windows gives the folder no short form")
    short_home = Path(short_form)
    given = with_the_path_limit_prefix(home).replace("\\", slash)
    engine = start_engine_with_fake(
        env={"USERPROFILE": given, "HOME": given},
        fail=f"could not read {home / 'holiday.png'}",
        stderr=f"native library loaded from {short_home.as_posix().upper()}/lib.dll",
    )
    write_image(tmp_path / "input.png", 8, 8)

    run_job(engine, job_run(tmp_path))
    stop(engine)

    log = engine.log()
    assert "Traceback" in log
    for spelling in (home, short_home):
        assert str(spelling).lower() not in log.lower()
        assert spelling.as_posix().lower() not in log.lower()
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "native library loaded from ~/lib.dll" in log


@pytest.fixture
def home_past_the_path_limit(tmp_path: Path) -> Iterator[Path]:
    """A folder whose long form is longer than Windows' path limit of 260 characters,
    made and removed through the ``\\\\?\\`` prefix that lifts the limit."""
    top = tmp_path / "Long Folder Name 0 Of The Home"
    home = top.joinpath(*(f"Long Folder Name {n} Of The Home" for n in range(1, 9)))
    os.makedirs(f"\\\\?\\{home}")
    yield home
    shutil.rmtree(f"\\\\?\\{top}", ignore_errors=True)


@pytest.mark.parametrize("spelling", ["as it is", "with a .. part", "on a share"])
def test_the_home_folder_s_short_form_is_replaced_when_its_long_form_is_past_the_path_limit(
    start_engine_with_fake: StartEngine,
    tmp_path: Path,
    home_past_the_path_limit: Path,
    spelling: str,
):
    # %USERPROFILE% names the home folder in a mix of short parent folders and its long
    # last part. Its long form is past Windows' path limit, which only the \\?\ prefix
    # lifts unless long paths are turned on.
    home = home_past_the_path_limit
    short_form = windows_short_form(Path(f"\\\\?\\{home}"))
    if short_form is None:
        pytest.skip("Windows gives the folder no short form")
    short_home = Path(short_form.removeprefix("\\\\?\\"))
    if spelling == "on a share":
        home, short_home = through_the_share(home), through_the_share(short_home)
    mixed_home = short_home.parent / home.name
    if spelling == "with a .. part":
        parent = short_home.parent
        mixed_home = parent.parent / "Elsewhere" / ".." / parent.name / home.name
    engine = start_engine_with_fake(
        env={"USERPROFILE": str(mixed_home), "HOME": str(mixed_home)},
        fail=f"could not read {short_home / 'holiday.png'}",
        stderr=f"native library loaded from {short_home.as_posix().upper()}/lib.dll",
    )
    write_image(tmp_path / "input.png", 8, 8)

    run_job(engine, job_run(tmp_path))
    stop(engine)

    log = engine.log()
    assert "Traceback" in log
    for spelling in (home, short_home, mixed_home):
        assert str(spelling).lower() not in log.lower()
        assert spelling.as_posix().lower() not in log.lower()
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "native library loaded from ~/lib.dll" in log


def test_the_engine_starts_and_logs_when_the_home_folder_does_not_exist(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    # Windows gives a folder that doesn't exist no short form.
    home = tmp_path / "Missing Home Of Test User"
    engine = start_engine_with_fake(
        env={"USERPROFILE": str(home), "HOME": str(home)},
        fail=f"could not read {home / 'holiday.png'}",
    )
    write_image(tmp_path / "input.png", 8, 8)

    assert_valid(engine.request(HELLO), "EngineHelloResponse")
    run_job(engine, job_run(tmp_path))
    stop(engine)

    log = engine.log()
    assert f"Engine {__version__} started" in log
    assert f"could not read ~{os.sep}holiday.png" in log
    assert "Engine stopped" in log


def test_the_log_rotates_at_5_mb_and_keeps_5_files(local_app_data: Path):
    # Written before the Engine starts, which creates the folder and opens the log itself.
    log_folder = local_app_data / "MintMancer" / "logs"
    log_folder.mkdir(parents=True)
    (log_folder / "engine.log").write_text("newest\n" + "x" * MAX_BYTES, encoding="utf-8")
    for n in range(1, 5):
        (log_folder / f"engine.log.{n}").write_text(f"older {n}\n", encoding="utf-8")

    engine = EngineProcess(local_app_data)
    try:
        assert_valid(engine.request(HELLO), "EngineHelloResponse")
        stop(engine)
    finally:
        engine.stop()

    files = sorted(p.name for p in log_folder.iterdir())
    assert files == ["engine.log", *(f"engine.log.{n}" for n in range(1, 5))]
    assert (log_folder / "engine.log.1").read_text(encoding="utf-8").startswith("newest")
    assert (log_folder / "engine.log.4").read_text(encoding="utf-8") == "older 3\n"
    assert "Engine stopped" in engine.log()
    assert (log_folder / "engine.log").stat().st_size < MAX_BYTES


def test_the_engine_runs_when_its_log_folder_cannot_be_written(local_app_data: Path):
    # A file where the MintMancer folder should be.
    (local_app_data / "MintMancer").write_text("", encoding="utf-8")
    engine = EngineProcess(local_app_data)
    try:
        assert_valid(engine.request(HELLO), "EngineHelloResponse")
        stop(engine)
    finally:
        engine.stop()


def test_the_log_is_in_the_temporary_folder_when_local_app_data_is_relative(tmp_path: Path):
    """As the App reads it: a relative %LOCALAPPDATA% would name a different folder for the
    Engine, which starts in its Python's folder, than for the App."""
    temporary = tmp_path / "temp"
    temporary.mkdir()
    working_directory = tmp_path / "cwd"
    working_directory.mkdir()
    # The App's temporary folder is the one Windows gives (GetTempPath): TMP before TEMP.
    other = tmp_path / "other-temp"
    other.mkdir()
    env = {k: v for k, v in os.environ.items() if k.upper() != "TMPDIR"}
    env |= {"TMP": str(temporary), "TEMP": str(other)}
    engine = EngineProcess(Path("MintMancer"), env, cwd=working_directory)
    try:
        engine.request({"jsonrpc": "2.0", "id": 1, "method": "engine.hello"})
        exit_code, _ = engine.close()
    finally:
        engine.stop()

    assert exit_code == 0
    assert (temporary / "MintMancer" / "logs" / "engine.log").is_file()
    assert list(working_directory.iterdir()) == []
    assert list(other.iterdir()) == []
