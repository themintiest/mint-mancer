"""Checking a `job.run` request: which Job it names, and whether the Engine can run it."""

import threading
from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path

from mintmancer_engine.architectures import DeviceFacts, Model
from mintmancer_engine.devices import free_memory_bytes
from mintmancer_engine.jobs.availability import Availability, DeviceStatus
from mintmancer_engine.jobs.tasks import TASKS, TaskRun

_JOB_RUN_PARAMS = {"job_id", "task", "input_path", "output_path", "model", "device", "params"}


class InvalidJob(Exception):
    """The `job.run` parameters don't name a Job the Engine can run."""


class ModelUnavailable(Exception):
    """The `job.run` names a Model that isn't installed, or isn't usable, or that no Runtime
    can run on the Job's Device."""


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

    Raises InvalidJob when they are invalid or name an unknown Device; then ModelUnavailable
    when the Model named can't be used; then InvalidJob when the Device can't be used; then
    ModelUnavailable when no Runtime can run the Model on the Device.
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
    device = availability.device(_string(params, "device"))
    if device is None:
        raise InvalidJob("unknown device")
    # An unusable Model is reported as such whatever the Device, even when no Runtime is
    # available and so no Device is usable either.
    if not availability.model_usable(model_id):
        raise ModelUnavailable(model_id)
    if device.reason is not None:
        raise InvalidJob("unusable device")
    model = availability.model_for(model_id, device)
    if model is None:
        raise ModelUnavailable(model_id)
    return PreparedJob(
        id=job_id,
        run=run,
        input_path=input_path,
        output_path=output_path,
        model=model,
        device=_facts(device),
        cancel=threading.Event(),
    )


def _facts(status: DeviceStatus) -> DeviceFacts:
    """The Device, with a fresh snapshot of its free memory."""
    device = status.device
    return DeviceFacts(id=device.id, kind=device.kind, free_memory_bytes=free_memory_bytes(device))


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
