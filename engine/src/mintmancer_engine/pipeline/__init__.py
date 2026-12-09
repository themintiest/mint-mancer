"""The pipeline of the Image Upscaling Task: one Job, from input file to output file.

It reads the image, runs it through the Model's ImageUpscaler, resamples from the Native
scale to the Target scale and writes the output. It provides the Job's progress and
cancellation context, and knows nothing about how an implementation does its work.
"""

import logging
import threading
from collections.abc import Callable, Mapping
from pathlib import Path

from mintmancer_engine.architectures import REGISTRY, DeviceFacts, ImageUpscaler, Model
from mintmancer_engine.imaging import read_image, resample, write_image

logger = logging.getLogger(__name__)

type ReportProgress = Callable[[int, int], None]


class Cancelled(Exception):
    """The Job was cancelled."""


class JobContext:
    """The `ctx` an ImageUpscaler receives: progress reporting and cancellation checks."""

    def __init__(self, report: ReportProgress, cancel: threading.Event) -> None:
        self._report = report
        self._cancel = cancel

    def report(self, done: int, total: int) -> None:
        self._report(done, total)

    def raise_if_cancelled(self) -> None:
        if self._cancel.is_set():
            raise Cancelled


def upscaler_for(model: Model) -> ImageUpscaler | None:
    factory = REGISTRY.get((model.architecture, model.runtime))
    return None if factory is None else factory()


def prepare(params: Mapping[str, object]) -> "ImageUpscalingJob":
    """Check the Task's parameters. Raises ValueError when they are invalid."""
    target_scale = params.get("target_scale")
    if not isinstance(target_scale, int) or isinstance(target_scale, bool) or target_scale < 1:
        raise ValueError("target_scale must be an integer of at least 1")
    if params.keys() - {"target_scale"}:
        raise ValueError(f"unknown parameters: {sorted(params.keys() - {'target_scale'})}")
    return ImageUpscalingJob(target_scale)


class ImageUpscalingJob:
    def __init__(self, target_scale: int) -> None:
        self.target_scale = target_scale

    def __call__(
        self,
        *,
        input_path: Path,
        output_path: Path,
        model: Model,
        device: DeviceFacts,
        report: ReportProgress,
        cancel: threading.Event,
    ) -> Path:
        """Run the Job and return the path of its Preview."""
        ctx = JobContext(report, cancel)
        ctx.raise_if_cancelled()
        image = read_image(input_path)
        height, width = image.shape[:2]

        upscaler = upscaler_for(model)
        if upscaler is None:
            raise LookupError(f"no implementation for {model.architecture}/{model.runtime}")
        upscaler.load(model, device)
        upscaled = upscaler.upscale(image, ctx)
        ctx.raise_if_cancelled()

        target_size = (width * self.target_scale, height * self.target_scale)
        if self.target_scale != model.native_scale:
            upscaled = resample(upscaled, *target_size)
        ctx.raise_if_cancelled()
        write_image(output_path, upscaled)
        logger.info("Wrote %s (%s x %s)", output_path.name, *target_size)
        # The output is its own Preview for now.
        return output_path
