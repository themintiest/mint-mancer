"""Runtime checks: whether each Runtime the Engine supports actually works here.

A Runtime is available only when it works, never because a Package or a flag says so. No
module imports a Runtime at the top level: the Engine must start with no Runtime installed,
so a Runtime is imported only inside a function, here or in its implementations.
"""

import importlib
import logging
from collections.abc import Callable

logger = logging.getLogger(__name__)

type RuntimeCheck = Callable[[], bool]


def torch_imports() -> bool:
    """PyTorch is available when `torch` imports."""
    try:
        torch = importlib.import_module("torch")
    except Exception:  # A broken install fails in many ways: ImportError, OSError for DLLs, ...
        logger.warning("PyTorch is unavailable: torch doesn't import", exc_info=True)
        return False
    logger.info("PyTorch %s is available", getattr(torch, "__version__", "?"))
    return True


# Runtime id -> its check. Every Runtime the Engine has implementations for is listed.
RUNTIME_CHECKS: dict[str, RuntimeCheck] = {
    "torch": torch_imports,
}
