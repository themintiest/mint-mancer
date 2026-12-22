"""The seams between tiles: a Job run as several tiles against the same Job run as one.

A real Model's output pixels depend on input pixels farther away than a tile's edge, which
is what makes seams. The fake upscaler does the same when it blurs its input (`blur`, the
blur's radius in input pixels) before enlarging it.
"""

from collections.abc import Callable
from pathlib import Path

import numpy as np
from conftest import EngineProcess, assert_valid
from job_requests import job_run, read_image, run_job, write_image
from PIL import Image

type StartEngine = Callable[..., EngineProcess]

SCALE = 2
# Smaller than one CPU tile each way, so that it runs as one tile unless that runs out of
# memory; it then runs as 2 x 2 tiles, whose seams cross at (SEAM, SEAM).
WIDTH, HEIGHT = 240, 200
SEAM = 120
TOO_SMALL_FOR_ONE_TILE = 200


def upscale(engine: EngineProcess, tmp_path: Path, *, tiles: int) -> np.ndarray:
    """The output of a Job on `input.png`, which ran as `tiles` tiles, as signed integers."""
    notifications, response = run_job(engine, job_run(tmp_path, target_scale=SCALE))
    assert_valid(response, "JobRunResponse")
    assert len(notifications) == tiles
    return read_image(tmp_path / "output.png").astype(int)


def tiled_minus_untiled(start: StartEngine, tmp_path: Path, blur: int) -> np.ndarray:
    untiled = upscale(start(blur=blur), tmp_path, tiles=1)
    engine = start(blur=blur, oom_above=TOO_SMALL_FOR_ONE_TILE)
    return upscale(engine, tmp_path, tiles=4) - untiled


def test_tiled_output_matches_untiled_output_at_the_seams(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """Every output pixel depends on input pixels up to 16 px away, and each tile sees at
    least that far past every pixel it contributes."""
    # Black and white blocks of 12 px, so that the blur leaves strong contrast. With context
    # of 10 px, a tile would end inside a block and miss the next one, within the blur's reach.
    blocks = np.random.default_rng(0).integers(0, 2, (HEIGHT // 12 + 1, WIDTH // 12, 3)) * 255
    pixels = blocks.repeat(12, axis=0).repeat(12, axis=1)[:HEIGHT].astype(np.uint8)
    Image.fromarray(pixels).save(tmp_path / "input.png")

    difference = np.abs(tiled_minus_untiled(start_engine_with_fake, tmp_path, blur=16))

    band = np.zeros(difference.shape[:2], dtype=bool)
    near = slice((SEAM - 40) * SCALE, (SEAM + 40) * SCALE)
    band[near, :] = band[:, near] = True
    # One level for rounding.
    assert difference[band].max() <= 1
    assert difference.max() <= 1


def test_what_a_tile_cannot_see_fades_in_across_the_seam_instead_of_making_a_line(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """Every output pixel depends on input pixels farther away than any tile sees, as a real
    Model's can. The tiles then disagree at a seam, and are blended across it."""
    y, x = np.mgrid[0:HEIGHT, 0:WIDTH]
    gradient = np.stack([x / WIDTH, y / HEIGHT, (x + y) / (WIDTH + HEIGHT)], axis=2)
    Image.fromarray((gradient * 255).astype(np.uint8)).save(tmp_path / "input.png")

    difference = tiled_minus_untiled(start_engine_with_fake, tmp_path, blur=96)

    # The tiles do disagree, or this would test nothing.
    assert np.abs(difference).max() >= 5
    # From one output pixel to the next, the difference never jumps, at the seams or
    # where they cross.
    assert np.abs(np.diff(difference, axis=0)).max() <= 2
    assert np.abs(np.diff(difference, axis=1)).max() <= 2


def test_tiles_of_different_sizes_join_without_a_trace(
    start_engine_with_fake: StartEngine, tmp_path: Path
):
    """Running out of memory after the first tile leaves smaller tiles next to a larger one,
    so that tiles meet at T-junctions as well as at corners."""
    pixels = write_image(tmp_path / "input.png", 600, 560)
    # Little memory per pixel, so that tiles start at 256 px. The first one, in a corner,
    # has context on two sides only and fits; the next has it on three sides and doesn't.
    engine = start_engine_with_fake(cpu_bytes_per_pixel=1024, oom_above=300)

    notifications, response = run_job(engine, job_run(tmp_path, target_scale=SCALE))

    assert_valid(response, "JobRunResponse")
    done = [n["params"]["done"] for n in notifications]
    assert done[0] == 256 * 256
    assert done[1] - done[0] == 128 * 128
    expected = pixels.repeat(SCALE, axis=0).repeat(SCALE, axis=1)
    assert np.array_equal(read_image(tmp_path / "output.png"), expected)
