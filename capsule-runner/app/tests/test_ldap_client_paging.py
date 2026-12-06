"""ldap_client.search reads every page: Active Directory answers at most 1000 entries at a time."""
from app.shared import ldap_client


class _PagedConn:
    def __init__(self, total: int, page_limit: int = 1000):
        self.items = list(range(total))
        self.page_limit = page_limit
        self.calls: list[dict] = []
        self.entries: list = []
        self.result: dict = {}

    def search(self, *, paged_size, paged_cookie, size_limit, **_):
        start = int(paged_cookie or 0)
        size = min(paged_size, self.page_limit)
        self.calls.append({"start": start, "size": size, "size_limit": size_limit})
        self.entries = self.items[start:start + size]
        end = start + len(self.entries)
        cookie = str(end).encode() if end < len(self.items) else b""
        self.result = {"controls": {ldap_client.PAGED_RESULTS: {"value": {"size": 0, "cookie": cookie}}}}
        return True


def test_every_page_is_read_beyond_the_1000_of_active_directory():
    conn = _PagedConn(1591)
    found = ldap_client.search(conn, base_dn="DC=corp,DC=local", search_filter="(objectClass=group)", attributes=["cn"], limit=5000)
    assert found == list(range(1591))
    assert len(conn.calls) == 4 and all(c["size"] == ldap_client.PAGE_SIZE for c in conn.calls)


def test_the_limit_still_holds():
    conn = _PagedConn(1591)
    found = ldap_client.search(conn, base_dn="DC=x", search_filter="(objectClass=user)", attributes=[], limit=700)
    assert found == list(range(700))


def test_one_page_without_cookie():
    conn = _PagedConn(12)
    assert ldap_client.search(conn, base_dn="DC=x", search_filter="(cn=*)", attributes=[], limit=50) == list(range(12))
    assert len(conn.calls) == 1
