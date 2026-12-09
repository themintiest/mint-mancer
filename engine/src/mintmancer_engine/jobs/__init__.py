"""Jobs: `job.run` and `job.cancel`, the Tasks keyed by Task id, and failure codes.

One Job runs at a time, on a worker thread. Failures are mapped here to the protocol's
error codes; the modules below raise their own exceptions.
"""

import logging
import threading
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

from mintmancer_engine.architectures import DeviceFacts, Model, OutOfMemory
from mintmancer_engine.devices import detect_devices
from mintmancer_engine.imaging import UnreadableImage
from mintmancer_engine.pipeline import Cancelled, prepare

logger = logging.getLogger(__name__)

type ReportProgress = Callable[[str, int, int], None]


class TaskRun(Protocol):
    """One prepared Job of a Task. Returns the path of the output's Preview."""

    def __call__(
        self,
        *,
        input_path: Path,
        output_path: Path,
        model: Model,
        device: DeviceFacts,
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

# Model id -> Model: the Models the Engine can run. None are installed yet.
MODELS: dict[str, Model] = {}

# Exceptions from below -> the protocol's error code. Anything else is `internal`.
ERROR_CODES: dict[type[Exception], str] = {
    Cancelled: "cancelled",
    OutOfMemory: "out_of_memory",
    UnreadableImage: "unsupported_input",
}

_JOB_RUN_PARAMS = {"job_id", "task", "input_path", "output_path", "model", "device", "params"}


class InvalidJob(Exception):
    """The `job.run` parameters don't name a Job the Engine can run."""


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


@dataclass(frozen=True)
class _PreparedJob:
    id: str
    run: TaskRun
    input_path: Path
    output_path: Path
    model: Model
    device: DeviceFacts
    cancel: threading.Event


class JobRunner:
    """Runs one Job at a time on a worker thread and cancels it on request."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._current: _PreparedJob | None = None
        self._thread: threading.Thread | None = None

    def start(
        self,
        params: Mapping[str, object],
        report: ReportProgress,
        finished: Callable[[JobOutcome], None],
    ) -> None:
        """Start a Job. Raises InvalidJob or Busy; otherwise `finished` is called exactly once."""
        with self._lock:
            if self._current is not None:
                raise Busy
            job = _prepare(params)
            self._current = job
            self._thread = threading.Thread(
                target=self._run, args=(job, report, finished), name=f"job-{job.id}"
            )
            self._thread.start()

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
        self, job: _PreparedJob, report: ReportProgress, finished: Callable[[JobOutcome], None]
    ) -> None:
        outcome = _outcome(job, report)
        with self._lock:
            self._current = None
        finished(outcome)


def _outcome(job: _PreparedJob, report: ReportProgress) -> JobOutcome:
    logger.info(
        "Job %s: %s -> %s with %s on %s",
        job.id,
        job.input_path.name,
        job.output_path.name,
        job.model.id,
        job.device.id,
    )
    try:
        preview_path = job.run(
            input_path=job.input_path,
            output_path=job.output_path,
            model=job.model,
            device=job.device,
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


def _prepare(params: Mapping[str, object]) -> _PreparedJob:
    unknown = params.keys() - _JOB_RUN_PARAMS
    if unknown:
        raise InvalidJob(f"unknown parameters: {sorted(unknown)}")
    job_id = _string(params, "job_id")
    task = TASKS.get(_string(params, "task"))
    if task is None:
        raise InvalidJob("unknown task")
    model = MODELS.get(_string(params, "model"))
    if model is None:
        raise InvalidJob("unknown model")
    input_path = _absolute_path(params, "input_path")
    output_path = _absolute_path(params, "output_path")
    task_params = params.get("params")
    if not isinstance(task_params, dict):
        raise InvalidJob("params must be an object")
    try:
        run = task.prepare(task_params)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a dict above
    except ValueError as error:
        raise InvalidJob(str(error)) from error
    return _PreparedJob(
        id=job_id,
        run=run,
        input_path=input_path,
        output_path=output_path,
        model=model,
        device=_usable_device(_string(params, "device")),
        cancel=threading.Event(),
    )


def _usable_device(device_id: str) -> DeviceFacts:
    """The Device named, with a fresh snapshot of its free memory."""
    device = next((d for d in detect_devices() if d.id == device_id), None)
    if device is None or not device.usable:
        raise InvalidJob("unknown or unusable device")
    return DeviceFacts(id=device.id, kind=device.kind, free_memory_bytes=device.free_memory_bytes)


def _string(params: Mapping[str, object], name: str) -> str:
    value = params.get(name)
    if not isinstance(value, str) or not value:
        raise InvalidJob(f"{name} must be a non-empty string")
    return value


def _absolute_path(params: Mapping[str, object], name: str) -> Path:
    path = Path(_string(params, name))
    if not path.is_absolute():
        raise InvalidJob(f"{name} must be an absolute path")
    return path
