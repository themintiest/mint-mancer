"""Architectures: the upscaling contract, its implementations and their registry.

This module is shared by every upscaling Task. The Job layer (`jobs`, `image_upscaling`)
uses only the contract and the registry; it never learns whether or how an implementation
tiles.
"""

from mintmancer_engine.architectures.contract import (
    Cancelled,
    Context,
    DeviceFacts,
    Image,
    ImageUpscaler,
    Model,
    OutOfMemory,
    UpscalerFactory,
    WeightsFile,
)
from mintmancer_engine.architectures.registry import REGISTRY
from mintmancer_engine.architectures.runtime_report import RuntimeCheck, RuntimeReport
from mintmancer_engine.architectures.runtimes import RUNTIME_CHECKS
from mintmancer_engine.architectures.tiled import TileUpscaler, tiled
from mintmancer_engine.devices import DeviceReason

__all__ = [
    "REGISTRY",
    "RUNTIME_CHECKS",
    "Cancelled",
    "Context",
    "DeviceFacts",
    "DeviceReason",
    "Image",
    "ImageUpscaler",
    "Model",
    "OutOfMemory",
    "RuntimeCheck",
    "RuntimeReport",
    "TileUpscaler",
    "UpscalerFactory",
    "WeightsFile",
    "tiled",
]
