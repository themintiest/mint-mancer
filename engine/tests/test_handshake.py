"""The handshake and the JSON-RPC framing, through the real Engine process."""

import json

import pytest
from conftest import SCHEMA, EngineProcess, assert_valid
from jsonschema import Draft202012Validator

HELLO = {"jsonrpc": "2.0", "id": 1, "method": "engine.hello"}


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


def test_hello_always_lists_a_usable_cpu(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    cpus = [d for d in devices if d["kind"] == "cpu"]
    assert len(cpus) == 1
    assert cpus[0]["status"] == "usable"
    assert cpus[0]["name"]


def test_hello_lists_an_nvidia_gpu_or_says_why_there_is_none(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    gpus = [d for d in devices if d["kind"] == "cuda"]
    assert gpus
    for gpu in gpus:
        if gpu["status"] == "unusable":
            assert gpu["reason"]["code"] in {"no_nvidia_gpu", "driver_too_old", "detection_failed"}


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
def test_a_supported_nvidia_gpu_is_usable(engine: EngineProcess):
    devices = engine.request(HELLO)["result"]["devices"]

    usable = [d for d in devices if d["kind"] == "cuda" and d["status"] == "usable"]
    assert usable
    assert usable[0]["name"]
    assert usable[0]["memory_bytes"] > 0
