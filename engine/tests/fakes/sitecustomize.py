"""The fake upscaler, injected into the real Engine process for tests.

Python imports `sitecustomize` at startup from the import path, so tests that start the
Engine with this folder on PYTHONPATH get the fake registered before the Engine runs.
The Engine itself carries no test code.

The fake is a nearest-neighbour upscaler at the Model's Native scale, registered through
`tiled()` like any tile-based implementation, for the `fake` Runtime with its own Runtime
check, and again for a second Runtime, `fake_spare`, so that a Model can have weights for
two Runtimes. Its Models (`fake_x2`, `fake_x4`) come from a Model package that the tests
install, as every Model does. Environment variables configure it:

- MINTMANCER_FAKE_OOM_ABOVE: raise OutOfMemory for tiles whose longer side exceeds this.
- MINTMANCER_FAKE_TILE_DELAY: seconds to sleep per tile, to give cancellation time.
- MINTMANCER_FAKE_FAIL: when set, every tile raises an unexpected error, whose message
  is the variable's value.
- MINTMANCER_FAKE_STDERR: text that every tile writes straight to file descriptor 2,
  as a native library would.
- MINTMANCER_FAKE_RUNTIME_BROKEN: when set, the `fake` Runtime is unavailable, as a
  Runtime that fails to import is.
- MINTMANCER_FAKE_SPARE_RUNTIME_BROKEN: when set, the `fake_spare` Runtime is unavailable.
- MINTMANCER_FAKE_RUNTIME_RAISES: when set, the `fake` Runtime's check raises, as a
  check can fail in a way nobody planned for.
- MINTMANCER_FAKE_RUNTIME_STDOUT: text that the `fake` Runtime's check prints, and writes
  straight to file descriptor 1, as a library might when it is imported.
"""

import os
import time

import numpy as np

from mintmancer_engine.architectures import (
    REGISTRY,
    RUNTIME_CHECKS,
    DeviceFacts,
    Model,
    OutOfMemory,
    tiled,
)

ARCHITECTURE = "fake_nearest"
RUNTIME = "fake"
SPARE_RUNTIME = "fake_spare"


class FakeNearestTiles:
    def __init__(self) -> None:
        self.scale = 0
        self.oom_above = int(os.environ.get("MINTMANCER_FAKE_OOM_ABOVE", "0")) or None
        self.delay = float(os.environ.get("MINTMANCER_FAKE_TILE_DELAY", "0"))
        self.fail = os.environ.get("MINTMANCER_FAKE_FAIL")
        self.stderr = os.environ.get("MINTMANCER_FAKE_STDERR")

    def load(self, model: Model, device: DeviceFacts) -> None:
        self.scale = model.native_scale

    def upscale_tile(self, tile: np.ndarray) -> np.ndarray:
        if self.stderr:
            os.write(2, self.stderr.encode("utf-8") + b"\n")
        if self.fail:
            raise RuntimeError(f"the fake upscaler was told to fail: {self.fail}")
        if self.oom_above is not None and max(tile.shape[:2]) > self.oom_above:
            raise OutOfMemory
        if self.delay:
            time.sleep(self.delay)
        return tile.repeat(self.scale, axis=0).repeat(self.scale, axis=1)


def fake_runtime_works() -> bool:
    banner = os.environ.get("MINTMANCER_FAKE_RUNTIME_STDOUT")
    if banner:
        print(f"print: {banner}", flush=True)  # noqa: T201  # what a noisy library does
        os.write(1, f"fd 1: {banner}\n".encode())
    if "MINTMANCER_FAKE_RUNTIME_RAISES" in os.environ:
        raise RuntimeError("the fake Runtime's check was told to raise")
    return "MINTMANCER_FAKE_RUNTIME_BROKEN" not in os.environ


def fake_spare_runtime_works() -> bool:
    return "MINTMANCER_FAKE_SPARE_RUNTIME_BROKEN" not in os.environ


REGISTRY[(ARCHITECTURE, RUNTIME)] = tiled(FakeNearestTiles)
REGISTRY[(ARCHITECTURE, SPARE_RUNTIME)] = tiled(FakeNearestTiles)
RUNTIME_CHECKS[RUNTIME] = fake_runtime_works
RUNTIME_CHECKS[SPARE_RUNTIME] = fake_spare_runtime_works
