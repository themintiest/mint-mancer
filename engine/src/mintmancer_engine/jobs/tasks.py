"""The Tasks the Engine can run, keyed by Task id."""

import threading
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from mintmancer_engine.architectures import DeviceFacts, ImageUpscaler, Model
from mintmancer_engine.image_upscaling import prepare


class TaskRun(Protocol):
    """One prepared Job of a Task. Returns the path of the output's Preview.

    `load_upscaler` gives the Model's ImageUpscaler, loaded on the Device, from the Model
    cache, and raises WeightsMismatch when the Model's weights don't match their checksum.
    The Task calls it at most once, when it is ready to upscale (after reading its input,
    so that a Job with unreadable input loads nothing), and never once the Job is cancelled.
    A second call raises RuntimeError, a programming error: the Job fails as `internal`.
    """

    def __call__(
        self,
        *,
        input_path: Path,
        output_path: Path,
        model: Model,
        device: DeviceFacts,
        load_upscaler: Callable[[], ImageUpscaler],
        report: Callable[[int, int], None],
        cancel: threading.Event,
    ) -> Path: ...


@dataclass(frozen=True)
class TaskInfo:
    media_type: str
    # Checks the Task's own parameters (raising ValueError) and returns the Job to run.
    prepare: Callable[[Mapping[str, object]], TaskRun]


# Task id -> Task. The one mapping the Engine dispatches Jobs from.
TASKS: dict[str, TaskInfo] = {
    "image_upscaling": TaskInfo(media_type="image", prepare=prepare),
}
