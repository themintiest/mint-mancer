"""The Vulkan probe: the Engine's first contact with Vulkan, in a child process of its own.

A graphics driver that crashes inside `vkCreateInstance` takes its whole process down, which
Python can't catch. So the Engine runs this module once at startup, as
`python -I -m mintmancer_engine.devices.vulkan_probe`, and creates a Vulkan instance in its
own process only after the probe has succeeded.

It writes one JSON object, on one line, to its stdout and exits with 0: `{"devices": [...]}`,
each physical device with the fields of `PhysicalDevice`, in the loader's enumeration order;
or `{"unavailable": <code>, "detail": <text>}` when Vulkan can't be used, with the code a
Device reason (`no_vulkan_driver` or `detection_failed`). Native code that prints to stdout
(a driver or a layer) is sent to stderr instead, so the line stands alone.
"""

import dataclasses
import json
import os
import sys

from mintmancer_engine.devices.dll_search import limit_dll_search
from mintmancer_engine.devices.vulkan_api import VulkanInstance, VulkanUnavailable


def probe() -> dict[str, object]:
    try:
        instance = VulkanInstance()
    except VulkanUnavailable as error:
        return {"unavailable": error.code, "detail": str(error)}
    try:
        return {"devices": [dataclasses.asdict(d) for d in instance.physical_devices()]}
    except VulkanUnavailable as error:
        return {"unavailable": error.code, "detail": str(error)}
    finally:
        instance.destroy()


def main() -> None:
    limit_dll_search()
    sys.stdout.flush()
    report = os.fdopen(os.dup(1), "w", encoding="utf-8")
    os.dup2(2, 1)
    with report:
        report.write(json.dumps(probe()) + "\n")


if __name__ == "__main__":
    main()
