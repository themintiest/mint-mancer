"""The oldest Engine version that each built Package names.

App 1.0.0 ships Engine 0.1.0, the ncnn Runtime package and `realesrgan-x4plus`. Setup of a
later App overwrites those two Packages, and a cancelled one puts the old Engine back but not
them, so the old Engine must still accept them.
"""

import json
import subprocess
import sys
from pathlib import Path

SCRIPTS = Path(__file__).resolve().parents[1] / "scripts"

# Run in the scripts' own folder, as `python scripts/<name>.py` does.
OLDEST_ENGINES = """
import json, sys
from pathlib import Path
import build_model_packages as models, build_runtime_packages as runtimes
runtimes.package_license = lambda folder: {}
manifests = [models.manifest(package) for package in models.PACKAGES]
manifests.append(runtimes.manifest(Path(sys.argv[1]), "1.0.0"))
print(json.dumps({m["id"]: m["compatible_engine"] for m in manifests}))
"""


def test_each_package_names_the_oldest_engine_that_can_use_it(tmp_path: Path):
    result = subprocess.run(
        [sys.executable, "-c", OLDEST_ENGINES, str(tmp_path)],
        cwd=SCRIPTS,
        capture_output=True,
        text=True,
        check=True,
    )

    assert json.loads(result.stdout) == {
        "ncnn": {"min": "0.1.0"},
        "realesrgan-x4plus": {"min": "0.1.0"},
        "realesr-general-x4v3": {"min": "0.2.0"},
        "span-nomos8k-otf-medium": {"min": "0.1.0"},
    }
