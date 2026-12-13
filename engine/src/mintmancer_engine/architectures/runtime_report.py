"""What a Runtime's check reports: whether the Runtime works, and which Devices it can use."""

from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field

from mintmancer_engine.devices import Device, DeviceReason


@dataclass(frozen=True)
class RuntimeReport:
    """Whether a Runtime works, and the Devices it can't use, by Device id, each with why.
    When it doesn't work, `refused` is ignored."""

    available: bool
    refused: Mapping[str, DeviceReason] = field(default_factory=dict[str, DeviceReason])


# Receives the Devices that `devices` detected, as hardware facts.
type RuntimeCheck = Callable[[Sequence[Device]], RuntimeReport]
