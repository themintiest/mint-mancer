"""The handlers of the protocol's methods: `engine.hello`, `job.run` and `job.cancel`."""

from collections.abc import Callable

from mintmancer_engine.devices import Device, detect_devices
from mintmancer_engine.jobs import (
    TASKS,
    Availability,
    Busy,
    InvalidJob,
    JobFailed,
    JobOutcome,
    JobRunner,
    JobSucceeded,
    LicenseFiles,
    ModelStatus,
    PackageStatus,
    Reason,
    RuntimeStatus,
)
from mintmancer_engine.rpc.messages import (
    INVALID_PARAMS,
    INVALID_REQUEST,
    JOB_FAILED,
    PROTOCOL_VERSION,
    Json,
    RpcError,
)


def hello(
    engine_version: str, availability: Availability, params: Json, request_id: int | str | None
) -> Json:
    if params:
        raise RpcError(INVALID_PARAMS, "engine.hello takes no parameters")
    return {
        "protocol_version": PROTOCOL_VERSION,
        "engine_version": engine_version,
        "devices": [_device_json(device) for device in detect_devices()],
        "packages": [_package_json(package) for package in availability.packages],
        "runtimes": [_runtime_json(runtime) for runtime in availability.runtimes],
        "models": [_model_json(model) for model in availability.models],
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


def _with_reason(message: Json, reason: Reason | None, ok: str, not_ok: str) -> Json:
    message["status"] = ok if reason is None else not_ok
    if reason is not None:
        message["reason"] = {"code": reason.code, "params": dict(reason.params)}
    return message


def _license_json(license: LicenseFiles) -> Json:
    return {"id": license.id, "files": [str(path) for path in license.files]}


def _package_json(package: PackageStatus) -> Json:
    message: Json = {"id": package.id, "version": package.version}
    if package.kind is not None:
        message["kind"] = package.kind
    if package.license is not None:
        message["license"] = _license_json(package.license)
    return _with_reason(message, package.reason, "ok", "broken")


def _runtime_json(runtime: RuntimeStatus) -> Json:
    return _with_reason({"id": runtime.id}, runtime.reason, "available", "unavailable")


def _model_json(status: ModelStatus) -> Json:
    model = status.model
    message: Json = {
        "id": model.id,
        "architecture": model.architecture,
        "runtime": model.runtime,
        "native_scale": model.native_scale,
        "content_type": status.content_type,
        "package": status.package,
        "license": _license_json(status.license),
    }
    return _with_reason(message, status.reason, "usable", "unusable")


def _job_outcome_response(request_id: int | str, outcome: JobOutcome) -> Json:
    match outcome:
        case JobSucceeded(output_path, preview_path):
            result: Json = {"output_path": str(output_path), "preview_path": str(preview_path)}
            return {"jsonrpc": "2.0", "id": request_id, "result": result}
        case JobFailed(code):
            error: Json = {"code": JOB_FAILED, "message": "Job failed"}
            error["data"] = {"code": code, "params": {}}
            return {"jsonrpc": "2.0", "id": request_id, "error": error}
