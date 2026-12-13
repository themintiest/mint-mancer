"""Where the process searches for DLLs: only System32, the Python's own folder and folders
added on purpose (`os.add_dll_directory`, as PyTorch adds its own), never the working folder
or PATH.

A DLL loaded by bare name, as ncnn loads a Vulkan driver when the Vulkan loader fails, or as
a Vulkan driver or layer can load its own, would otherwise be searched for there. Both the
Engine and its Vulkan probe call it first, before any Runtime or Vulkan is loaded.
"""

import ctypes
import logging
import sys

logger = logging.getLogger(__name__)

# LOAD_LIBRARY_SEARCH_SYSTEM32 | LOAD_LIBRARY_SEARCH_DEFAULT_DIRS
_SYSTEM32_AND_DEFAULT_DIRS = 0x00000800 | 0x00001000


def limit_dll_search() -> None:
    if sys.platform != "win32":
        return
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    if kernel32.SetDefaultDllDirectories(_SYSTEM32_AND_DEFAULT_DIRS):
        logger.info("DLL search: System32 and the Engine's own folders only")
    else:
        logger.warning("SetDefaultDllDirectories failed: %s", ctypes.get_last_error())
