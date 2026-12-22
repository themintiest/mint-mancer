"""A fake Vulkan probe, run in place of the Engine's own when MINTMANCER_FAKE_VULKAN_PROBE is
set (see sitecustomize.py). Its argument says what it does:

- `crash`: dies with an access violation, as a graphics driver can inside vkCreateInstance.
- `crash-garbled`: writes bytes that are no text in any code page to stdout and stderr,
  as a crashing driver's diagnostics can be, then crashes.
- `hang`: never finishes, in user mode: a process stuck inside a driver call may end only when
  the call returns, which no test simulates. It runs `endless_process.py`, which names its
  process in the file MINTMANCER_FAKE_CHILD_PID_FILE names, when that is set.
- anything else: the path of a file whose bytes it writes to stdout, as the probe's output.
"""

import ctypes
import runpy
import sys
from pathlib import Path

what = sys.argv[1]
if what == "crash":
    ctypes.string_at(0)
elif what == "crash-garbled":
    for stream in (sys.stdout, sys.stderr):
        stream.buffer.write(b"\x81\x8d\x8f\x90\x9d\xff\n")
        stream.flush()
    ctypes.string_at(0)
elif what == "hang":
    runpy.run_path(str(Path(__file__).with_name("endless_process.py")))
else:
    sys.stdout.buffer.write(Path(what).read_bytes())
