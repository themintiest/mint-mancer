"""A child process of the Engine's that never finishes by itself. When
MINTMANCER_FAKE_CHILD_PID_FILE is set, it writes its process id to the file that names, so that
a test can watch the process.
"""

import os
import time
from pathlib import Path

pid_file = os.environ.get("MINTMANCER_FAKE_CHILD_PID_FILE")
if pid_file:
    # Renamed into place, so that a test never reads half of it.
    unfinished = Path(f"{pid_file}.unfinished")
    unfinished.write_text(str(os.getpid()), encoding="utf-8")
    unfinished.replace(pid_file)
time.sleep(3600)
