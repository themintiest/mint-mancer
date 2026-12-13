"""The handshake and the JSON-RPC framing, through the real Engine process."""

import json
import re
import subprocess

import pytest
from conftest import SCHEMA, EngineProcess, assert_valid
from gpu_memory import NVIDIA_SMI
from jsonschema import Draft202012Validator

HELLO = {"jsonrpc": "2.0", "id": 1, "method": "engine.hello"}
UUID = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
NVIDIA = 0x10DE


def test_the_protocol_schema_is_valid():
    Draft202012Validator.check_schema(SCHEMA)


def test_hello_reports_the_protocol_version_devices_models_and_tasks(engine: EngineProcess):
    assert_valid(HELLO, "EngineHelloRequest")

    response = engine.request(HELLO)

    assert_valid(response, "EngineHelloResponse")
    assert response["id"] == 1
    result = response["result"]
    assert result["protocol_version"] == SCHEMA["x-protocol-version"]
    assert {"id": "image_upscaling", "media_type": "image"} in result["tasks"]
    assert result["models"] == []


def test_hello_lists_the_cpu_by_its_hardware_id(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    cpus = [d for d in devices if d["kind"] == "cpu"]
    assert len(cpus) == 1
    assert cpus[0]["id"] == "cpu"
    assert cpus[0]["name"]


def test_hello_lists_each_gpu_by_its_vulkan_uuid_or_says_why_there_is_none(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    gpus = [d for d in devices if d["kind"] == "gpu"]
    assert gpus
    for gpu in gpus:
        if "name" in gpu:
            assert re.fullmatch(UUID, gpu["id"])
            assert isinstance(gpu["vendor_id"], int)
            assert isinstance(gpu["device_id"], int)
        else:
            assert gpu["status"] == "unusable"
            assert gpu["reason"]["code"] in {"no_gpu", "no_vulkan_driver", "detection_failed"}


def test_hello_accepts_empty_params_and_string_ids(engine: EngineProcess):
    request = {"jsonrpc": "2.0", "id": "a", "method": "engine.hello", "params": {}}
    assert_valid(request, "EngineHelloRequest")

    response = engine.request(request)

    assert_valid(response, "EngineHelloResponse")
    assert response["id"] == "a"


def test_hello_rejects_unknown_params(engine: EngineProcess):
    response = engine.request({**HELLO, "params": {"x": 1}})

    assert_valid(response, "ErrorResponse")
    assert response["error"]["code"] == -32602


def test_an_unknown_method_is_an_error(engine: EngineProcess):
    response = engine.request({"jsonrpc": "2.0", "id": 7, "method": "engine.nope"})

    assert_valid(response, "ErrorResponse")
    assert response["id"] == 7
    assert response["error"]["code"] == -32601


@pytest.mark.parametrize(
    ("line", "code"),
    [
        (b"{not json", -32700),
        (b"[1, 2]", -32600),
        (b'{"jsonrpc": "1.0", "id": 1, "method": "engine.hello"}', -32600),
    ],
)
def test_a_malformed_message_is_an_error_and_the_engine_keeps_running(
    engine: EngineProcess, line: bytes, code: int
):
    engine.send_line(line)
    response = engine.receive()

    assert_valid(response, "ErrorResponse")
    assert response["error"]["code"] == code
    assert_valid(engine.request(HELLO), "EngineHelloResponse")


def test_the_engine_exits_cleanly_when_stdin_closes(engine: EngineProcess):
    engine.send(HELLO)

    exit_code, stdout = engine.close()

    assert exit_code == 0
    lines = stdout.splitlines()
    assert len(lines) == 1
    assert_valid(json.loads(lines[0]), "EngineHelloResponse")


@pytest.mark.gpu
def test_an_nvidia_gpu_has_its_cuda_uuid_as_its_id(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    nvidia = [d for d in devices if d["kind"] == "gpu" and d.get("vendor_id") == NVIDIA]
    assert nvidia
    assert {d["id"] for d in nvidia} <= nvidia_smi_uuids()
    assert nvidia[0]["name"]
    assert nvidia[0]["memory_bytes"] > 0
    assert nvidia[0]["driver_version"]


def nvidia_smi_uuids() -> set[str]:
    """The UUIDs of the NVIDIA GPUs, as nvidia-smi gives them, without its `GPU-` prefix."""
    result = subprocess.run(
        [str(NVIDIA_SMI), "--query-gpu=uuid", "--format=csv,noheader"],
        capture_output=True,
        text=True,
        check=True,
    )
    return {line.strip().removeprefix("GPU-") for line in result.stdout.splitlines() if line}
