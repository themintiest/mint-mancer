"""A fake Vulkan probe, run in place of the Engine's own when MINTMANCER_FAKE_VULKAN_PROBE is
set (see sitecustomize.py). Its argument says what it does:

- `crash`: dies with an access violation, as a graphics driver can inside vkCreateInstance.
- `hang`: never finishes.
- anything else: the path of a file whose text it writes to stdout, as the probe's output.
"""

import ctypes
import sys
import time
from pathlib import Path

what = sys.argv[1]
if what == "crash":
    ctypes.string_at(0)
elif what == "hang":
    time.sleep(3600)
else:
    sys.stdout.write(Path(what).read_text(encoding="utf-8"))
