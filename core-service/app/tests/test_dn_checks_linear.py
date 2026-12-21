"""DN checks of the zones, the access requests and the provisioning: same answers as before, and linear time on the
inputs CodeQL flagged (overlapping repeats that backtracked for ever on a long crafted string)."""
import time

import pytest

from app.api.access_requests import _looks_like_dn
from app.api.zones import _is_dn


@pytest.mark.parametrize("value, ok", [
    ("OU=Groupes,DC=example,DC=test", True),
    ("  OU=Groupes , DC=example ,DC=test  ", True),
    ("OU=Paris\\, Lyon,DC=example,DC=test", True),
    ("OU=a b c,DC=test", True),
    ("OU=Groupes", True),
    ("OU=Groupes,", False),
    ("OU=a=b,DC=test", False),
    ("Groupes", False),
    ("OU =Groupes,DC=test", False),
])
def test_zone_dn(value: str, ok: bool) -> None:
    assert _is_dn(value) is ok


@pytest.mark.parametrize("value, ok", [
    ("CN=Jean Dupont,OU=Users,DC=example,DC=test", True),
    (" CN=x, OU=y ", True),
    ("CN=x", False),
    ("jean.dupont", False),
    ("CN=,OU=y", False),
])
def test_access_request_dn_shape(value: str, ok: bool) -> None:
    assert _looks_like_dn(value) is ok


def test_crafted_inputs_answer_at_once() -> None:
    crafted = ["A=+,A=" + "\\" * 2 + " " * 50_000 + "!", "A=+,A=+" + " " * 50_000 + "!", "A=" + " " * 50_000 + ",!"]
    started = time.monotonic()
    for value in crafted:
        _is_dn(value)
        _looks_like_dn(value)
    assert time.monotonic() - started < 1


def test_provisioning_dn_normalisation_is_linear() -> None:
    from app.api.governance.provisioning import _canonicalize_target_ou_dn

    assert _canonicalize_target_ou_dn("ou=Groupes, dc=example,DC=test") == "OU=Groupes,DC=example,DC=test"
    started = time.monotonic()
    assert _canonicalize_target_ou_dn("OU=" + " " * 50_000 + "x,DC=test") == "OU=x,DC=test"
    with pytest.raises(ValueError):
        _canonicalize_target_ou_dn("OU=Groupes,A" + " " * 50_000 + "!")
    assert time.monotonic() - started < 1
