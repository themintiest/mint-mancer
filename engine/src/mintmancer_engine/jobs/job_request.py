"""Checking a `job.run` request: which Job it names, and whether the Engine can run it."""

import threading
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

from mintmancer_engine.architectures import DeviceFacts, Model
from mintmancer_engine.devices import detect_devices
from mintmancer_engine.jobs.availability import Availability
from mintmancer_engine.jobs.tasks import TASKS, TaskRun

_JOB_RUN_PARAMS = {"job_id", "task", "input_path", "output_path", "model", "device", "params"}


class InvalidJob(Exception):
    """The `job.run` parameters don't name a Job the Engine can run."""


class ModelUnavailable(Exception):
    """The `job.run` names a Model that isn't installed, or isn't usable."""


@dataclass(frozen=True)
class PreparedJob:
    id: str
    run: TaskRun
    input_path: Path
    output_path: Path
    model: Model
    device: DeviceFacts
    cancel: threading.Event


def prepare_job(params: Mapping[str, object], availability: Availability) -> PreparedJob:
    """Check the `job.run` parameters.

    Raises InvalidJob when they are invalid, and then ModelUnavailable when the Model named
    can't be used.
    """
    unknown = params.keys() - _JOB_RUN_PARAMS
    if unknown:
        raise InvalidJob(f"unknown parameters: {sorted(unknown)}")
    job_id = _string(params, "job_id")
    task = TASKS.get(_string(params, "task"))
    if task is None:
        raise InvalidJob("unknown task")
    model_id = _string(params, "model")
    input_path = _absolute_path(params, "input_path")
    output_path = _absolute_path(params, "output_path")
    task_params = params.get("params")
    if not isinstance(task_params, dict):
        raise InvalidJob("params must be an object")
    try:
        run = task.prepare(task_params)  # pyright: ignore[reportUnknownArgumentType]  # checked to be a dict above
    except ValueError as error:
        raise InvalidJob(str(error)) from error
    device = _usable_device(_string(params, "device"))
    model = availability.usable_model(model_id)
    if model is None:
        raise ModelUnavailable(model_id)
    return PreparedJob(
        id=job_id,
        run=run,
        input_path=input_path,
        output_path=output_path,
        model=model,
        device=device,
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
