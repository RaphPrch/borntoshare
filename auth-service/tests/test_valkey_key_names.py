"""The Valkey account of a worker on another server may list key names (KEYS, for dramatiq): a session id (the cookie)
or an OIDC state never appears in one, only its digest."""
from __future__ import annotations

import fnmatch

from app.schemas.auth import UserInfo
from app.services import oidc
from app.services.session_store import ValkeySessionStore


class FakeValkey:
    def __init__(self) -> None:
        self.values: dict[str, str] = {}
        self.sets: dict[str, set[str]] = {}

    def set(self, name, value, ex=None):
        self.values[name] = value

    def get(self, name):
        return self.values.get(name)

    def getdel(self, name):
        return self.values.pop(name, None)

    def delete(self, name):
        self.values.pop(name, None)

    def sadd(self, name, value):
        self.sets.setdefault(name, set()).add(value)

    def srem(self, name, value):
        self.sets.get(name, set()).discard(value)

    def expire(self, name, seconds):
        return True

    def scan_iter(self, match="*", count=None):
        return [key for key in list(self.values) if fnmatch.fnmatchcase(key, match)]

    def names(self) -> list[str]:
        return [*self.values, *self.sets]


def _store() -> tuple[ValkeySessionStore, FakeValkey]:
    store = object.__new__(ValkeySessionStore)
    store._key_prefix = "bts:auth"
    store._client = FakeValkey()
    return store, store._client


def test_a_session_id_never_appears_in_a_key_name() -> None:
    store, client = _store()
    rec = store.create(UserInfo(identity_id="7", username="alice", auth_source="local"))

    assert all(rec.session_id not in name for name in client.names())
    assert store.get(rec.session_id).user.username == "alice"
    assert [r.session_id for r in store.list()] == [rec.session_id]

    store.delete(rec.session_id)
    assert store.get(rec.session_id) is None
    assert store.list() == []


def test_an_oidc_state_never_appears_in_a_key_name() -> None:
    states = oidc._StateStore()
    states._valkey = FakeValkey()
    pending = oidc.PendingLogin(**{field: "x" for field in oidc.PendingLogin.__dataclass_fields__})

    states.put("the-state-value", pending)

    assert all("the-state-value" not in name for name in states._valkey.names())
    assert states.pop("the-state-value") == pending
    assert states.pop("the-state-value") is None
