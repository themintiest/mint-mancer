"""Runtime checks: whether each Runtime the Engine supports actually works here, and which
Devices it can use.

A Runtime is available only when it works, never because a Package or a flag says so. Its
check receives the Devices that `devices` detected, as hardware facts, and names those it
can't use, each with a reason; a Device is usable when an available Runtime can use it. No
module imports a Runtime at the top level: the Engine must start with no Runtime installed,
so a Runtime is imported only inside a function, here or in its implementations.
"""

from mintmancer_engine.architectures.ncnn_runtime import ncnn_check
from mintmancer_engine.architectures.runtime_report import RuntimeCheck
from mintmancer_engine.architectures.torch_runtime import torch_check

# Runtime id -> its check. Every Runtime the Engine has implementations for is listed. When
# no available Runtime can use a Device, it is reported with the reason of the first one
# listed here that refuses it: ncnn, which runs on any vendor's GPU, comes first, so a GPU
# that no Runtime can use is explained by what it lacks for ncnn.
RUNTIME_CHECKS: dict[str, RuntimeCheck] = {
    "ncnn": ncnn_check,
    "torch": torch_check,
}
