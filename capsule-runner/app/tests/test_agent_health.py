from __future__ import annotations

import sys
from pathlib import Path

from fastapi.testclient import TestClient

_ROOT = Path(__file__).resolve().parents[2]
if str(_ROOT) not in sys.path:
    sys.path.insert(0, str(_ROOT))

import valkey

from app import main as agent


class _Valkey:
    def __init__(self, up: bool) -> None:
        self.up = up

    def ping(self) -> None:
        if not self.up:
            raise ConnectionError("valkey down")


def test_health_needs_a_dramatiq_process_and_the_job_queue(monkeypatch) -> None:
    client = TestClient(agent.app)

    monkeypatch.setattr(agent, "_dramatiq_processes", lambda: 2)
    monkeypatch.setattr(valkey.Valkey, "from_url", classmethod(lambda cls, *a, **k: _Valkey(True)))
    up = client.get("/health")
    assert up.status_code == 200 and up.json()["data"]["checks"] == {"workers": "ok", "job_queue": "ok"}

    monkeypatch.setattr(agent, "_dramatiq_processes", lambda: 0)
    down = client.get("/health")
    assert down.status_code == 503 and down.json()["ok"] is False
    assert down.json()["data"]["checks"]["workers"] == "no Dramatiq process"

    monkeypatch.setattr(agent, "_dramatiq_processes", lambda: 2)
    monkeypatch.setattr(valkey.Valkey, "from_url", classmethod(lambda cls, *a, **k: _Valkey(False)))
    assert client.get("/health").status_code == 503


def test_liveness_answers_without_workers_nor_queue(monkeypatch) -> None:
    monkeypatch.setattr(agent, "_dramatiq_processes", lambda: 0)
    monkeypatch.setattr(valkey.Valkey, "from_url", classmethod(lambda cls, *a, **k: _Valkey(False)))
    client = TestClient(agent.app)
    assert client.get("/health/live").json() == {"status": "ok", "service": "capsule-runner"}
    assert client.get("/health").status_code == 503
