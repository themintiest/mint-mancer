"""Black-box tests: start the real Engine process and observe what it does."""

import re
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


def test_the_engine_version_is_dot_separated_digits():
    # Packages name the core Engine versions they work with, compared part by part as
    # numbers. A suffix such as `rc1` or `+local` couldn't be compared, so it isn't allowed.
    assert re.fullmatch(r"[0-9]+(\.[0-9]+)*", __version__)
