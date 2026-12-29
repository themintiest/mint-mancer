"""The Model cache: the one Model the Engine keeps loaded between Jobs, whatever their Task.

Loading a Model reads its weights and moves them to the Device, so the ImageUpscaler of the
last Job stays loaded. A Job with the same Model on the same Device uses it as it is; a Job
with another Model or Device replaces it. Nothing is unloaded otherwise: restarting the
Engine releases it.

Before a Model is loaded, each of its weights files for the Runtime it runs on is checked
against the SHA-256 that its Model package's manifest gives, for every Model whatever its
implementation. A Model that is kept loaded isn't checked again.
"""

import hashlib
import logging

from mintmancer_engine.architectures import REGISTRY, DeviceFacts, ImageUpscaler, Model

logger = logging.getLogger(__name__)


class WeightsMismatch(Exception):
    """A Model's weights file can't be read, or doesn't match its checksum in its Model
    package's manifest."""


class ModelCache:
    def __init__(self) -> None:
        self._key: tuple[Model, str] | None = None
        self._upscaler: ImageUpscaler | None = None

    def upscaler(self, model: Model, device: DeviceFacts) -> ImageUpscaler:
        """The ImageUpscaler of `model`, loaded on `device`.

        Raises WeightsMismatch, having loaded nothing, when a weights file can't be read or
        doesn't match its checksum. The Model loaded until then stays loaded in that case.
        """
        key = (model, device.id)
        if self._key == key and self._upscaler is not None:
            logger.info("Model %s is already loaded on %s", model.id, device.id)
            return self._upscaler
        factory = REGISTRY.get((model.architecture, model.runtime))
        if factory is None:
            raise LookupError(f"no implementation for {model.architecture}/{model.runtime}")
        _check_weights(model)
        # Let go of the Model loaded so far first, so the two never hold memory at once.
        self._key = None
        self._upscaler = None
        logger.info("Loading Model %s on %s", model.id, device.id)
        upscaler = factory()
        upscaler.load(model, device)
        self._key = key
        self._upscaler = upscaler
        return upscaler


def _check_weights(model: Model) -> None:
    for weights in model.weights:
        try:
            with weights.path.open("rb") as file:
                found = hashlib.file_digest(file, "sha256").hexdigest()
        except OSError as error:
            # It was there when the Engine started.
            logger.warning(
                "Model %s can't be used: its weights file, %s, can't be read: %s",
                model.id,
                weights.path.name,
                error.strerror,
            )
            raise WeightsMismatch(model.id) from error
        if found != weights.sha256:
            logger.warning(
                "Model %s can't be used: its weights file, %s, doesn't match its checksum",
                model.id,
                weights.path.name,
            )
            raise WeightsMismatch(model.id)
