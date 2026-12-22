"""How closely two outputs of the same image match, for tests that compare Runtimes,
precisions or Devices."""

import numpy as np

# Beyond the average: at most this share of output values differ by more than SMALL, and
# none by more than LARGE, so that a fault in one place, such as a misplaced tile or a
# visible seam, can't hide in the PSNR. Tiles cut at different places differ next to their
# seams: over tile sizes from 150 to 256 px, the CPU's output is at most 13 levels off.
SMALL, LARGE = 8, 32
MAX_SHARE_ABOVE_SMALL = 0.001


def psnr(a: np.ndarray, b: np.ndarray) -> float:
    """The peak signal-to-noise ratio of two 8-bit images, in dB."""
    mse = np.mean((a.astype(np.float64) - b.astype(np.float64)) ** 2)
    return float("inf") if mse == 0 else 10 * np.log10(255**2 / mse)


def assert_matches(output: np.ndarray, expected: np.ndarray, min_psnr: float) -> None:
    """`output` matches `expected` to within `min_psnr`, with few values off by more than
    SMALL and none by more than LARGE."""
    assert output.shape == expected.shape
    difference = np.abs(output.astype(int) - expected.astype(int))
    assert psnr(output, expected) >= min_psnr
    assert (difference > SMALL).mean() <= MAX_SHARE_ABOVE_SMALL
    assert difference.max() <= LARGE
