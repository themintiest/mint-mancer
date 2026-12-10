"""The fake upscaler, injected into the real Engine process for tests.

Python imports `sitecustomize` at startup from the import path, so tests that start the
Engine with this folder on PYTHONPATH get the fake registered before the Engine runs.
The Engine itself carries no test code.

The fake is a nearest-neighbour upscaler at the Model's Native scale, registered through
`tiled()` like any tile-based implementation. Environment variables configure it:

- MINTMANCER_FAKE_OOM_ABOVE: raise OutOfMemory for tiles whose longer side exceeds this.
- MINTMANCER_FAKE_TILE_DELAY: seconds to sleep per tile, to give cancellation time.
- MINTMANCER_FAKE_FAIL: when set, every tile raises an unexpected error, whose message
  is the variable's value.
- MINTMANCER_FAKE_STDERR: text that every tile writes straight to file descriptor 2,
  as a native library would.
"""

import os
import time

import numpy as np

from mintmancer_engine.architectures import REGISTRY, DeviceFacts, Model, OutOfMemory, tiled
from mintmancer_engine.jobs import MODELS

ARCHITECTURE = "fake_nearest"
RUNTIME = "fake"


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


REGISTRY[(ARCHITECTURE, RUNTIME)] = tiled(FakeNearestTiles)
for scale in (2, 4):
    MODELS[f"fake_x{scale}"] = Model(
        id=f"fake_x{scale}", architecture=ARCHITECTURE, runtime=RUNTIME, native_scale=scale
    )
