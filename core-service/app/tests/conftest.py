from __future__ import annotations

import os

import pytest

# Every request to core-service carries the token shared by the services
os.environ.setdefault("INTERNAL_TOKEN", "tests-internal-token")
TEST_INTERNAL_HEADERS = {"X-Internal-Token": os.environ["INTERNAL_TOKEN"]}

# Governance settings require a Dramatiq broker URL; the broker never connects in tests.
os.environ.setdefault("CAPSULE_BROKER_URL", "redis://localhost:6379/15")
# Required settings; no test opens a real database
for _name, _value in {"DB_HOST": "db.test", "DB_NAME": "borntoshare", "DB_USER": "b2s_app", "DB_PASSWORD": "tests"}.items():
    os.environ.setdefault(_name, _value)


@pytest.fixture(autouse=True)
def _fresh_folder_rows():
    """The list of folders is cached a few seconds in the process: never from one test to the next."""
    from app.services import policies

    policies.forget_folder_rows()
    yield
    policies.forget_folder_rows()
