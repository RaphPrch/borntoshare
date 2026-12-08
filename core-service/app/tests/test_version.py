"""One version for BornToShare: the Python services (b2s_common.version) and the web interface (package.json) agree,
and the offline kit turns a pre-release tag into an rpm version lower than the release."""
import json
import re
import subprocess
from pathlib import Path

from b2s_common.version import VERSION

ROOT = Path(__file__).resolve().parents[3]


def test_the_interface_has_the_version_of_the_services():
    assert json.loads((ROOT / "frontend-service/package.json").read_text())["version"] == VERSION


def test_the_version_is_a_release_or_a_pre_release():
    assert re.fullmatch(r"\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?", VERSION)


def test_the_kit_reads_a_pre_release_tag():
    kit = (ROOT / "packaging/offline/build-kit.sh").read_text()
    pattern = re.search(r'\[\[ "\$TAG" =~ (\^v.*?\$) \]\]', kit).group(1)
    script = f'TAG=v{VERSION}; [[ "$TAG" =~ {pattern} ]] && echo "${{BASH_REMATCH[1]}}${{BASH_REMATCH[4]:+~${{BASH_REMATCH[4]}}}}"'
    out = subprocess.run(["bash", "-c", script], capture_output=True, text=True, check=True).stdout.strip()
    assert out == VERSION.replace("-", "~", 1)
