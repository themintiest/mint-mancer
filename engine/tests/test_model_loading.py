"""Loading Models: the weights checksum, checked before a Model is loaded, and the Model
cache, which keeps the last loaded Model for the next Job.

Run through the real Engine process with the fake upscaler, whose Models (`fake_x2`,
`fake_x4`) come from a Model package each test installs. What was loaded is observed in
the Engine's log.
"""

from collections.abc import Callable
from pathlib import Path

import pytest
from conftest import EngineProcess, assert_valid
from gpu_memory import cuda_device, memory_held_elsewhere, require_torch
from job_requests import HELLO, assert_job_failed, assert_no_output, job_run, run_job, write_image
from package_folders import (
    FAKE_RUNTIME,
    FAKE_SPARE_RUNTIME,
    fake_model,
    model_manifest,
    write_package,
)

type StartEngine = Callable[..., EngineProcess]


def loads(engine: EngineProcess, model: str, device: str = "cpu") -> int:
    """How many times the Engine's log says it loaded `model` on `device`."""
    return engine.log().count(f"Loading Model {model} on {device}")


@pytest.fixture
def tampered_packages(packages_dir: Path) -> Path:
    """The fake Model package, installed with `fake_x2`'s weights file changed after its
    manifest was written, so that it no longer matches its checksum."""
    manifest, files = model_manifest()
    files["weights/fake_x2.bin"] = b"weights, altered"
    write_package(packages_dir, manifest, files)
    return packages_dir


def test_a_model_whose_weights_dont_match_their_checksum_is_unavailable(
    start_engine_with_fake: StartEngine, tampered_packages: Path, tmp_path: Path
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake(packages=tampered_packages)

    _, response = run_job(engine, job_run(tmp_path, model="fake_x2"))

    assert_job_failed(response, "model_unavailable")
    assert_no_output(tmp_path)
    assert loads(engine, "fake_x2") == 0
    mismatch = [line for line in engine.log().splitlines() if "checksum" in line]
    assert len(mismatch) == 1
    assert "fake_x2" in mismatch[0]
    assert "match" in mismatch[0]


def test_a_model_whose_weights_are_gone_since_the_start_is_unavailable(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path
):
    """As when another copy of the App replaces the Package, or an antivirus takes the file."""
    write_image(tmp_path / "input.png", 40, 30)
    manifest, files = model_manifest(models=[fake_model("fake_x2", 2, weights=TWO_FILE_WEIGHTS)])
    folder = write_package(packages_dir, manifest, files)
    engine = start_engine_with_fake(packages=packages_dir)
    engine.request(HELLO)
    (folder / "weights/fake_x2.bin").unlink()

    _, response = run_job(engine, job_run(tmp_path, model="fake_x2"))

    assert_job_failed(response, "model_unavailable")
    assert_no_output(tmp_path)
    assert loads(engine, "fake_x2") == 0
    assert "its weights file, fake_x2.bin, can't be read" in engine.log()


# A Model whose weights for the fake Runtime are two files, as ncnn's are, and for the
# spare Runtime one file.
TWO_FILE_WEIGHTS = {
    FAKE_RUNTIME: ["weights/fake_x2.param", "weights/fake_x2.bin"],
    FAKE_SPARE_RUNTIME: ["weights/fake_x2.spare"],
}


def install_with_altered(packages_dir: Path, altered: str) -> Path:
    """`fake_x2`, with the weights of TWO_FILE_WEIGHTS, installed with the weights file
    `altered` changed after its manifest was written."""
    manifest, files = model_manifest(models=[fake_model("fake_x2", 2, weights=TWO_FILE_WEIGHTS)])
    files[altered] = b"weights, altered"
    write_package(packages_dir, manifest, files)
    return packages_dir


@pytest.mark.parametrize("altered", TWO_FILE_WEIGHTS[FAKE_RUNTIME])
def test_every_weights_file_of_the_chosen_runtime_is_checked(
    start_engine_with_fake: StartEngine, packages_dir: Path, tmp_path: Path, altered: str
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake(packages=install_with_altered(packages_dir, altered))

    _, response = run_job(engine, job_run(tmp_path, model="fake_x2"))

    assert_job_failed(response, "model_unavailable")
    assert_no_output(tmp_path)
    assert loads(engine, "fake_x2") == 0
    mismatch = [line for line in engine.log().splitlines() if "checksum" in line]
    assert len(mismatch) == 1
    assert Path(altered).name in mismatch[0]


@pytest.mark.parametrize(
    ("altered", "broken", "outcome"),
    [
        # The fake Runtime runs the Job, so only its files matter.
        ("weights/fake_x2.spare", None, "succeeds"),
        # With the fake Runtime unavailable, the spare Runtime runs it, with its own file.
        ("weights/fake_x2.bin", FAKE_RUNTIME, "succeeds"),
        ("weights/fake_x2.spare", FAKE_RUNTIME, "model_unavailable"),
    ],
)
def test_only_the_weights_of_the_runtime_that_runs_the_job_are_checked(
    start_engine_with_fake: StartEngine,
    packages_dir: Path,
    tmp_path: Path,
    altered: str,
    broken: str | None,
    outcome: str,
):
    write_image(tmp_path / "input.png", 40, 30)
    env = {} if broken is None else {f"MINTMANCER_{broken.upper()}_RUNTIME_BROKEN": "1"}
    engine = start_engine_with_fake(packages=install_with_altered(packages_dir, altered), env=env)

    _, response = run_job(engine, job_run(tmp_path, model="fake_x2"))

    if outcome == "succeeds":
        assert_valid(response, "JobRunResponse")
    else:
        assert_job_failed(response, outcome)


def test_the_engine_keeps_running_after_a_checksum_mismatch(
    start_engine_with_fake: StartEngine, tampered_packages: Path, tmp_path: Path
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake(packages=tampered_packages)
    _, failed = run_job(engine, job_run(tmp_path, 1, model="fake_x2"))
    assert_job_failed(failed, "model_unavailable")

    # fake_x4's weights are intact.
    _, response = run_job(engine, job_run(tmp_path, 2, model="fake_x4", target_scale=4))

    assert_valid(response, "JobRunResponse")
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


def test_a_model_is_checked_again_when_a_later_job_asks_for_it(
    start_engine_with_fake: StartEngine, tampered_packages: Path, tmp_path: Path
):
    """A Model that failed its check isn't kept: every Job that names it fails the same way."""
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake(packages=tampered_packages)

    for request_id in (1, 2):
        _, response = run_job(engine, job_run(tmp_path, request_id, model="fake_x2"))
        assert_job_failed(response, "model_unavailable")


def test_a_job_whose_image_is_unreadable_neither_loads_its_model_nor_replaces_the_loaded_one(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """The image is read before the Model is loaded, so a Job that can't read it leaves the
    Model cache as it was."""
    write_image(tmp_path / "input.png", 40, 30)
    (tmp_path / "broken.png").write_bytes(b"not an image at all")
    engine = start_engine_with_fake()
    _, response = run_job(engine, job_run(tmp_path, 1, model="fake_x2"))
    assert_valid(response, "JobRunResponse")

    _, failed = run_job(
        engine, job_run(tmp_path, 2, model="fake_x4", target_scale=4, input_name="broken.png")
    )
    assert_job_failed(failed, "unsupported_input")
    _, response = run_job(engine, job_run(tmp_path, 3, model="fake_x2"))

    assert_valid(response, "JobRunResponse")
    assert loads(engine, "fake_x4") == 0
    assert loads(engine, "fake_x2") == 1
    assert engine.log().count("Model fake_x2 is already loaded on cpu") == 1


def test_an_unreadable_image_is_reported_before_its_models_weights_are_checked(
    start_engine_with_fake: StartEngine, tampered_packages: Path, tmp_path: Path
):
    (tmp_path / "input.png").write_bytes(b"not an image at all")
    engine = start_engine_with_fake(packages=tampered_packages)

    _, response = run_job(engine, job_run(tmp_path, model="fake_x2"))

    assert_job_failed(response, "unsupported_input")
    assert not [line for line in engine.log().splitlines() if "checksum" in line]


def test_a_second_job_with_the_same_model_and_device_does_not_load_it_again(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake()

    for request_id in (1, 2, 3):
        _, response = run_job(engine, job_run(tmp_path, request_id, model="fake_x2"))
        assert_valid(response, "JobRunResponse")

    assert loads(engine, "fake_x2") == 1
    assert engine.log().count("Model fake_x2 is already loaded on cpu") == 2


def test_a_job_with_another_model_replaces_the_loaded_one(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "input.png", 40, 30)
    engine = start_engine_with_fake()

    for request_id, model in enumerate(["fake_x2", "fake_x4", "fake_x2"], start=1):
        _, response = run_job(engine, job_run(tmp_path, request_id, model=model))
        assert_valid(response, "JobRunResponse")

    # The Engine keeps one Model: going back to fake_x2 loads it again.
    assert loads(engine, "fake_x2") == 2
    assert loads(engine, "fake_x4") == 1


def test_a_model_stays_loaded_after_a_job_that_failed_while_upscaling(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    write_image(tmp_path / "small.png", 30, 30)
    write_image(tmp_path / "large.png", 300, 280)
    # A 30 px image fits in one tile. The large one needs tiles with overlap, and every
    # such tile is over 40 px, so it runs out of memory even at the smallest tile size.
    engine = start_engine_with_fake(oom_above=40)
    _, response = run_job(engine, job_run(tmp_path, 1, input_name="small.png"))
    assert_valid(response, "JobRunResponse")

    _, failed = run_job(engine, job_run(tmp_path, 2, input_name="large.png"))
    assert_job_failed(failed, "out_of_memory")
    _, response = run_job(engine, job_run(tmp_path, 3, input_name="small.png"))

    assert_valid(response, "JobRunResponse")
    assert loads(engine, "fake_x2") == 1


@pytest.mark.gpu
def test_a_model_kept_loaded_sizes_its_tiles_for_the_memory_free_when_each_job_starts(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """Another program takes most of the GPU's memory between two Jobs with one Model."""
    require_torch()  # to take the GPU's memory
    engine = start_engine_with_fake()
    cuda = cuda_device(engine)
    write_image(tmp_path / "input.png", 520, 520)
    first, response = run_job(engine, job_run(tmp_path, 1, device=cuda))
    assert_valid(response, "JobRunResponse")

    with memory_held_elsewhere(cuda, leave_free=1 << 30):
        second, response = run_job(engine, job_run(tmp_path, 2, device=cuda))

    assert_valid(response, "JobRunResponse")
    assert loads(engine, "fake_x2", cuda) == 1
    # Progress is reported once per tile: less free memory, smaller and more tiles.
    assert len(second) > len(first)
