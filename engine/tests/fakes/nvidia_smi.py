"""A fake nvidia-smi, run in place of the real one when MINTMANCER_FAKE_NVIDIA_SMI is set (see
sitecustomize.py): it writes the text of the file named by its argument to stdout."""

import sys
from pathlib import Path

sys.stdout.write(Path(sys.argv[1]).read_text(encoding="utf-8"))
