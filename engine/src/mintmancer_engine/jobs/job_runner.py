"""The Job runner: one Job at a time on a worker thread, its Model from the Model cache, and
failures mapped to protocol codes.

Failures are mapped here to the protocol's error codes; the modules below raise their own
exceptions.
"""

import logging
import threading
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path

from mintmancer_engine.architectures import Cancelled, ImageUpscaler, OutOfMemory
from mintmancer_engine.imaging import UnreadableImage
from mintmancer_engine.jobs.availability import Availability
from mintmancer_engine.jobs.job_request import ModelUnavailable, PreparedJob, prepare_job
from mintmancer_engine.jobs.model_cache import ModelCache, WeightsMismatch

logger = logging.getLogger(__name__)

type ReportProgress = Callable[[str, int, int], None]

# Exceptions from below -> the protocol's error code. Anything else is `internal`.
ERROR_CODES: dict[type[Exception], str] = {
    Cancelled: "cancelled",
    ModelUnavailable: "model_unavailable",
    # A Model whose weights are gone or don't match their checksum can't be used.
    WeightsMismatch: "model_unavailable",
    OutOfMemory: "out_of_memory",
    # The RAM, outside a tile: the whole image is held there.
    MemoryError: "out_of_memory",
    UnreadableImage: "unsupported_input",
}


class Busy(Exception):
    """A Job is already running."""


@dataclass(frozen=True)
class JobSucceeded:
    output_path: Path
    preview_path: Path


@dataclass(frozen=True)
class JobFailed:
    code: str


type JobOutcome = JobSucceeded | JobFailed


class JobRunner:
    """Runs one Job at a time on a worker thread and cancels it on request.

    It holds the Engine's Model cache: Jobs run one at a time, so one cache serves them all.
    """

    def __init__(self, availability: Availability) -> None:
        self._availability = availability
        self._models = ModelCache()
        self._lock = threading.Lock()
        self._current: PreparedJob | None = None
        self._thread: threading.Thread | None = None

    def start(
        self,
        params: Mapping[str, object],
        report: ReportProgress,
        finished: Callable[[JobOutcome], None],
    ) -> None:
        """Start a Job. Raises InvalidJob or Busy; otherwise `finished` is called exactly once.

        A Job whose Model can't be used fails at once with `model_unavailable`.
        """
        with self._lock:
            if self._current is not None:
                raise Busy
            try:
                job = prepare_job(params, self._availability)
            except ModelUnavailable as error:
                logger.info("Model %s is unavailable", error)
            else:
                thread = threading.Thread(
                    target=self._run, args=(job, report, finished), name=f"job-{job.id}"
                )
                # Raises when Windows can't start a thread: then no Job is running. The
                # thread can't finish the Job before it is set below: that takes the lock.
                thread.start()
                self._current = job
                self._thread = thread
                return
        finished(JobFailed(ERROR_CODES[ModelUnavailable]))

    def cancel(self, job_id: str) -> None:
        """Ask the running Job to stop, if it is the one named. Returns at once."""
        with self._lock:
            if self._current is not None and self._current.id == job_id:
                logger.info("Cancelling Job %s", job_id)
                self._current.cancel.set()

    def shutdown(self) -> None:
        """Cancel the running Job, if any, and wait for it to stop."""
        with self._lock:
            thread = self._thread
            if self._current is not None:
                self._current.cancel.set()
        if thread is not None:
            thread.join()

    def _run(
        self, job: PreparedJob, report: ReportProgress, finished: Callable[[JobOutcome], None]
    ) -> None:
        outcome = _outcome(job, self._models, report)
        with self._lock:
            self._current = None
        finished(outcome)


def _load_once(load: Callable[[], ImageUpscaler]) -> Callable[[], ImageUpscaler]:
    """The Job's loader, which the Task's code may call at most once. A second call is a
    programming error: it raises RuntimeError, and the Job fails as `internal`."""
    called = False

    def load_upscaler() -> ImageUpscaler:
        nonlocal called
        if called:
            raise RuntimeError("programming error: the Job's loader was already called")
        called = True
        return load()

    return load_upscaler


def _outcome(job: PreparedJob, models: ModelCache, report: ReportProgress) -> JobOutcome:
    logger.info(
        "Job %s: %s -> %s with %s on %s, Runtime %s",
        job.id,
        job.input_path.name,
        job.output_path.name,
        job.model.id,
        job.device.id,
        job.model.runtime,
    )
    try:
        preview_path = job.run(
            input_path=job.input_path,
            output_path=job.output_path,
            model=job.model,
            device=job.device,
            load_upscaler=_load_once(lambda: models.upscaler(job.model, job.device)),
            report=lambda done, total: report(job.id, done, total),
            cancel=job.cancel,
        )
    except Exception as error:
        code = next((c for t, c in ERROR_CODES.items() if isinstance(error, t)), "internal")
        if code == "internal":
            logger.exception("Job %s failed", job.id)
        else:
            logger.info("Job %s failed: %s", job.id, code)
        return JobFailed(code)
    logger.info("Job %s done", job.id)
    return JobSucceeded(job.output_path, preview_path)
