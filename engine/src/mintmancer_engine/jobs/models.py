"""The Models the Engine can run."""

from mintmancer_engine.architectures import Model

# Model id -> Model: the Models the Engine can run. None are installed yet.
MODELS: dict[str, Model] = {}
