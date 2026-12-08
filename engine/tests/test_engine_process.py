"""Black-box tests: start the real Engine process and observe what it does."""

import subprocess
import sys

from mintmancer_engine import __version__


def test_engine_process_reports_its_version():
    result = subprocess.run(
        [sys.executable, "-m", "mintmancer_engine", "--version"],
        capture_output=True,
        text=True,
        timeout=30,
    )

    assert result.returncode == 0
    assert result.stdout.strip() == __version__
