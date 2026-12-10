"""The handlers of the protocol's methods: `engine.hello`, `job.run` and `job.cancel`."""

from collections.abc import Callable

from mintmancer_engine.devices import Device, detect_devices
from mintmancer_engine.jobs import (
    MODELS,
    TASKS,
    Busy,
    InvalidJob,
    JobFailed,
    JobOutcome,
    JobRunner,
    JobSucceeded,
)
from mintmancer_engine.rpc.messages import (
    INVALID_PARAMS,
    INVALID_REQUEST,
    JOB_FAILED,
    PROTOCOL_VERSION,
    Json,
    RpcError,
)


def hello(engine_version: str, params: Json, request_id: int | str | None) -> Json:
    if params:
        raise RpcError(INVALID_PARAMS, "engine.hello takes no parameters")
    return {
        "protocol_version": PROTOCOL_VERSION,
        "engine_version": engine_version,
        "devices": [_device_json(device) for device in detect_devices()],
        "models": [
            {"id": model.id, "architecture": model.architecture, "runtime": model.runtime}
            for model in MODELS.values()
        ],
        "tasks": [
            {"id": task_id, "media_type": task.media_type} for task_id, task in TASKS.items()
        ],
    }


def run_job(
    jobs: JobRunner, write: Callable[[Json], None], params: Json, request_id: int | str | None
) -> None:
    if request_id is None:
        raise RpcError(INVALID_REQUEST, "job.run needs a request id")

    def report(job_id: str, done: int, total: int) -> None:
        progress: Json = {"job_id": job_id, "done": done, "total": total}
        write({"jsonrpc": "2.0", "method": "job.progress", "params": progress})

    def finished(outcome: JobOutcome) -> None:
        write(_job_outcome_response(request_id, outcome))

    try:
        jobs.start(params, report, finished)
    except InvalidJob as error:
        raise RpcError(INVALID_PARAMS, str(error)) from error
    except Busy as error:
        raise RpcError(INVALID_REQUEST, "a Job is already running") from error


def cancel_job(jobs: JobRunner, params: Json, request_id: int | str | None) -> Json:
    job_id = params.get("job_id")
    if not isinstance(job_id, str) or params.keys() != {"job_id"}:
        raise RpcError(INVALID_PARAMS, "job.cancel takes a job_id")
    jobs.cancel(job_id)
    return {}


def _device_json(device: Device) -> Json:
    message: Json = {"id": device.id, "kind": device.kind}
    if device.name is not None:
        message["name"] = device.name
    if device.memory_bytes is not None:
        message["memory_bytes"] = device.memory_bytes
    if device.driver_version is not None:
        message["driver_version"] = device.driver_version
    if device.reason is None:
        message["status"] = "usable"
    else:
        message["status"] = "unusable"
        message["reason"] = {"code": device.reason.code, "params": dict(device.reason.params)}
    return message


def _job_outcome_response(request_id: int | str, outcome: JobOutcome) -> Json:
    match outcome:
        case JobSucceeded(output_path, preview_path):
            result: Json = {"output_path": str(output_path), "preview_path": str(preview_path)}
            return {"jsonrpc": "2.0", "id": request_id, "result": result}
        case JobFailed(code):
            error: Json = {"code": JOB_FAILED, "message": "Job failed"}
            error["data"] = {"code": code, "params": {}}
            return {"jsonrpc": "2.0", "id": request_id, "error": error}
