"""Hardware the machine doesn't have, given to the Engine through the fake's Vulkan probe
(see tests/fakes/sitecustomize.py), and the Devices the Engine then reports."""

import json
from pathlib import Path
from typing import Any

from conftest import EngineProcess, assert_valid
from job_requests import HELLO

NVIDIA = 0x10DE
AMD = 0x1002
GPU_UUID = "0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0"
CPU_TYPE_UUID = "11111111-2222-3333-4444-555555555555"


def physical_device(
    uuid: str = GPU_UUID,
    *,
    type: str = "discrete",
    vendor_id: int = AMD,
    device_id: int = 0x73BF,
    name: str = "AMD Radeon RX 6800",
    fp16_storage: bool = True,
    fp16_arithmetic: bool = True,
    driver_version: int = (2 << 22) | 302,
    memory_budget: bool = True,
) -> dict[str, Any]:
    """A physical device as the Vulkan probe reports it."""
    return {
        "uuid": uuid,
        "type": type,
        "vendor_id": vendor_id,
        "device_id": device_id,
        "name": name,
        "api_version": (1 << 22) | (3 << 12),
        "driver_version": driver_version,
        "fp16_storage": fp16_storage,
        "fp16_arithmetic": fp16_arithmetic,
        "heap_index": 0,
        "heap_bytes": 16 * 2**30,
        "memory_budget": memory_budget,
    }


def probe_output(tmp_path: Path, *devices: dict[str, Any]) -> Path:
    """A file holding the probe's output for `devices`, for MINTMANCER_FAKE_VULKAN_PROBE."""
    path = tmp_path / "probe.json"
    path.write_text(json.dumps({"devices": list(devices)}), encoding="utf-8")
    return path


def hello_devices(engine: EngineProcess) -> dict[str, Any]:
    response = engine.request(HELLO)
    assert_valid(response, "EngineHelloResponse")
    return {device["id"]: device for device in response["result"]["devices"]}
