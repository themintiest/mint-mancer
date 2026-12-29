"""The Image Upscaling Task: one Job, from input file to output file.

It reads the image, runs it through the Model's ImageUpscaler, resamples from the Native
scale to the Target scale and writes the output and its Preview. It provides the Job's
progress and cancellation context, and knows nothing about how an implementation does its
work. It loads the Model's ImageUpscaler through the loader that `jobs` gives it, once the
image has been read, so a Job whose image can't be read never loads a Model.
"""

import contextlib
import logging
import threading
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Literal

import numpy as np

from mintmancer_engine.architectures import (
    Cancelled,
    Context,
    DeviceFacts,
    Image,
    ImageUpscaler,
    Model,
)
from mintmancer_engine.imaging import (
    ImageFormat,
    Pixels,
    check_size,
    read_image,
    resample,
    write_image,
    write_preview,
)

logger = logging.getLogger(__name__)

type ReportProgress = Callable[[int, int], None]
type OutputFormat = Literal["png", "same_as_input"]

# The `output_format` parameter's values, as given in `job.run`.
OUTPUT_FORMATS: dict[str, OutputFormat] = {"png": "png", "same_as_input": "same_as_input"}
# The longest side of a Preview, in pixels.
PREVIEW_MAX_SIDE = 4096
_PARAMS = {"target_scale", "output_format"}


class JobContext:
    """The `ctx` an ImageUpscaler receives: the Job's Device, progress reporting and
    cancellation checks."""

    def __init__(
        self, device: DeviceFacts, report: ReportProgress, cancel: threading.Event
    ) -> None:
        self._device = device
        self._report = report
        self._cancel = cancel

    @property
    def device(self) -> DeviceFacts:
        return self._device

    def report(self, done: int, total: int) -> None:
        self._report(done, total)

    def raise_if_cancelled(self) -> None:
        if self._cancel.is_set():
            raise Cancelled


class _PassContext:
    """The `ctx` for one of several equal passes through the Model, reporting them as one."""

    def __init__(self, ctx: Context, index: int, count: int) -> None:
        self._ctx = ctx
        self._index = index
        self._count = count

    @property
    def device(self) -> DeviceFacts:
        return self._ctx.device

    def report(self, done: int, total: int) -> None:
        self._ctx.report(self._index * total + done, self._count * total)

    def raise_if_cancelled(self) -> None:
        self._ctx.raise_if_cancelled()


def preview_path_for(output_path: Path) -> Path:
    """Where the Preview of an output is written: next to it, as `<name>.preview.png`."""
    return output_path.with_name(f"{output_path.stem}.preview.png")


def prepare(params: Mapping[str, object]) -> "ImageUpscalingJob":
    """Check the Task's parameters. Raises ValueError when they are invalid."""
    unknown = params.keys() - _PARAMS
    if unknown:
        raise ValueError(f"unknown parameters: {sorted(unknown)}")
    target_scale = params.get("target_scale")
    if not isinstance(target_scale, int) or isinstance(target_scale, bool) or target_scale < 1:
        raise ValueError("target_scale must be an integer of at least 1")
    value = params.get("output_format", "png")
    output_format = OUTPUT_FORMATS.get(value) if isinstance(value, str) else None
    if output_format is None:
        raise ValueError(f"output_format must be one of {list(OUTPUT_FORMATS)}")
    return ImageUpscalingJob(target_scale, output_format)


class ImageUpscalingJob:
    def __init__(self, target_scale: int, output_format: OutputFormat = "png") -> None:
        self.target_scale = target_scale
        self.output_format: OutputFormat = output_format

    def __call__(
        self,
        *,
        input_path: Path,
        output_path: Path,
        model: Model,
        device: DeviceFacts,
        load_upscaler: Callable[[], ImageUpscaler],
        report: ReportProgress,
        cancel: threading.Event,
    ) -> Path:
        """Run the Job and return the path of its Preview.

        Colour and alpha each go through the Model; together they make the Job's progress.
        A Job that fails or is cancelled leaves neither the output nor the Preview behind.
        `load_upscaler` is called at most once, after the image is read and never once the
        Job is cancelled; what it raises propagates.
        """
        ctx = JobContext(device, report, cancel)
        ctx.raise_if_cancelled()
        source = read_image(input_path)
        height, width = source.color.shape[:2]
        target_size = (width * self.target_scale, height * self.target_scale)
        image_format: ImageFormat = "png" if self.output_format == "png" else source.format
        # Before any work: a write would find out only after the whole upscale.
        check_size(*target_size, image_format)

        ctx.raise_if_cancelled()
        upscaler = load_upscaler()
        ctx.raise_if_cancelled()
        passes = 1 if source.alpha is None else 2
        color = upscaler.upscale(source.color, _PassContext(ctx, 0, passes))
        alpha = None
        if source.alpha is not None:
            ctx.raise_if_cancelled()
            alpha = _upscale_alpha(upscaler, source.alpha, _PassContext(ctx, 1, passes))
        ctx.raise_if_cancelled()

        if self.target_scale != model.native_scale:
            color = resample(color, *target_size)
            alpha = None if alpha is None else resample(alpha, *target_size)
        ctx.raise_if_cancelled()

        preview_path = preview_path_for(output_path)
        try:
            write_image(output_path, color, alpha, image_format, source.metadata)
            ctx.raise_if_cancelled()
            write_preview(preview_path, color, alpha, source.metadata, PREVIEW_MAX_SIDE)
        except BaseException:
            # A failed write removes its own file, so only a finished output is left to remove.
            with contextlib.suppress(OSError):
                output_path.unlink(missing_ok=True)
            raise
        logger.info("Wrote %s (%s x %s, %s)", output_path.name, *target_size, image_format)
        return preview_path


def _upscale_alpha(upscaler: ImageUpscaler, alpha: Pixels, ctx: Context) -> Pixels:
    """Upscale alpha through the Model as a grey image, so its edges are as sharp as colour."""
    grey: Image = np.ascontiguousarray(np.repeat(alpha, 3, axis=2))
    upscaled = upscaler.upscale(grey, ctx)
    return upscaled.mean(axis=2, keepdims=True, dtype=np.float32)
