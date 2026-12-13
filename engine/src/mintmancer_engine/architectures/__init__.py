"""Architectures: the upscaling contract, its implementations and their registry.

This module belongs to the Image Upscaling Task. The Job layer (`jobs`, `pipeline`) uses
only the contract and the registry; it never learns whether or how an implementation tiles.
"""

from mintmancer_engine.architectures.contract import (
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
from mintmancer_engine.architectures.runtimes import RUNTIME_CHECKS, RuntimeCheck
from mintmancer_engine.architectures.tiled import TileUpscaler, tiled

__all__ = [
    "REGISTRY",
    "RUNTIME_CHECKS",
    "Context",
    "DeviceFacts",
    "Image",
    "ImageUpscaler",
    "Model",
    "OutOfMemory",
    "RuntimeCheck",
    "TileUpscaler",
    "UpscalerFactory",
    "WeightsFile",
    "tiled",
]
