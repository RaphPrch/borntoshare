"""One version per Python library in the whole product: a library pinned in several services (fastapi, pydantic,
valkey…) has the same version in each, so that the services, the offline kit (one set of wheels) and the images agree.
Dependabot bumps them together (.github/dependabot.yml, one group for every Python directory)."""
from __future__ import annotations

import re
from collections import defaultdict
from pathlib import Path

import pytest

REPO = Path(__file__).resolve().parents[3]
# Every requirements file of the repository; the 5S module too when it is beside it
FILES = sorted(
    path for pattern in ("*/requirements*.txt", "packaging/offline/*requirements*.txt") for path in REPO.glob(pattern)
)
PIN = re.compile(r"^\s*([A-Za-z0-9_.-]+)(?:\[[^\]]*\])?\s*==\s*([^\s;#]+)")


def pins() -> dict[str, dict[str, list[str]]]:
    found: dict[str, dict[str, list[str]]] = defaultdict(lambda: defaultdict(list))
    for path in FILES:
        for line in path.read_text(encoding="utf-8").splitlines():
            match = PIN.match(line)
            if match:
                name = re.sub(r"[-_.]+", "-", match.group(1)).lower()
                found[name][match.group(2)].append(str(path.relative_to(REPO)))
    return found


@pytest.mark.skipif(len(FILES) < 2, reason="the other services are not next to core-service (image build)")
def test_one_version_per_library() -> None:
    different = {name: dict(versions) for name, versions in pins().items() if len(versions) > 1}
    assert not different, f"a library pinned at several versions (change them together): {different}"


def test_every_requirement_is_pinned() -> None:
    loose = []
    for path in FILES:
        for line in path.read_text(encoding="utf-8").splitlines():
            line = line.split("#", 1)[0].strip()
            if line and not line.startswith("-") and not PIN.match(line):
                loose.append(f"{path.relative_to(REPO)}: {line}")
    assert not loose, f"requirements without an exact version (==): {loose}"
