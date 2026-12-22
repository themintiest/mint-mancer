"""What a Runtime's check reports: whether the Runtime works, and which Devices it can use."""

from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field

from mintmancer_engine.devices import Device, DeviceReason


@dataclass(frozen=True)
class RuntimeReport:
    """Whether a Runtime works, and the Devices it can't use, by Device id, each with why.
    `slow` holds the ids of Devices it can use but isn't fast on, so that a Job prefers any
    other Runtime there. When it doesn't work, `refused` and `slow` are ignored."""

    available: bool
    refused: Mapping[str, DeviceReason] = field(default_factory=dict[str, DeviceReason])
    slow: frozenset[str] = frozenset()


# Receives the Devices that `devices` detected, as hardware facts.
type RuntimeCheck = Callable[[Sequence[Device]], RuntimeReport]
