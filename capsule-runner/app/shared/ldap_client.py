from __future__ import annotations

import ssl
from typing import Any

from ldap3 import ALL, BASE, FIRST, LEVEL, SIMPLE, SUBTREE, Connection, Server, ServerPool, Tls
from ldap3.core.exceptions import LDAPSSLConfigurationError

from app.shared.name_resolution import hosts_of  # noqa: F401  (also used by the callers of ldap_client)

# Paged results control (RFC 2696): how many entries per answer, under the 1000 of Active Directory
PAGED_RESULTS = "1.2.840.113556.1.4.319"
PAGE_SIZE = 500


def tls_config(verify_tls: bool, ca_pem: str | None = None, server_name: str | None = None) -> Tls:
    """Certificate check set on the directory: its CA (PEM) and, for a host given by IP, the name in the certificate."""
    if not verify_tls:
        return Tls(validate=ssl.CERT_NONE)
    try:
        return Tls(
            validate=ssl.CERT_REQUIRED,
            ca_certs_data=(ca_pem or "").strip() or None,
            valid_names=[server_name.strip()] if (server_name or "").strip() else None,
        )
    except Exception as exc:
        raise LDAPSSLConfigurationError(f"Invalid LDAP CA certificate: {exc}") from exc




def _server(name: str, *, port: int, use_ssl: bool, verify_tls: bool, timeout: int, ca_pem: str | None, server_name: str | None) -> Server:
    from app.shared.name_resolution import address_for_tools

    address = address_for_tools(name)
    # Reached by its address, the server keeps its name for the certificate check
    if address != name and not (server_name or "").strip():
        server_name = name
    tls = tls_config(verify_tls, ca_pem, server_name) if use_ssl else None
    return Server(address, port=int(port), use_ssl=bool(use_ssl), get_info=ALL, connect_timeout=int(timeout), tls=tls)


def server_or_pool(*, host: str, port: int, use_ssl: bool, verify_tls: bool, timeout: int, ca_pem: str | None = None,
                   server_name: str | None = None):
    """One server, or several controllers tried in order (the first that answers is used: ldap3 ServerPool FIRST)."""
    names = hosts_of(host) or [str(host or "").strip()]
    servers = [_server(name, port=port, use_ssl=use_ssl, verify_tls=verify_tls, timeout=timeout, ca_pem=ca_pem,
                       server_name=server_name) for name in names]
    if len(servers) == 1:
        return servers[0]
    return ServerPool(servers, FIRST, active=1, exhaust=False)


def connect(
    *,
    host: str,
    port: int,
    use_ssl: bool,
    verify_tls: bool,
    timeout: int,
    ca_pem: str | None = None,
    server_name: str | None = None,
) -> Connection:
    server = server_or_pool(host=host, port=port, use_ssl=use_ssl, verify_tls=verify_tls, timeout=timeout, ca_pem=ca_pem,
                            server_name=server_name)
    return Connection(server, auto_bind=False, receive_timeout=int(timeout))


def bind(conn: Connection, *, bind_dn: str, password: str) -> bool:
    user = str(bind_dn or "").strip()
    pwd = str(password or "")
    # Force SIMPLE auth explicitly to avoid anonymous bind mode when the
    # connection was created without credentials.
    return bool(conn.rebind(user=user, password=pwd, authentication=SIMPLE))


def search(
    conn: Connection,
    *,
    base_dn: str,
    search_filter: str,
    attributes: list[str],
    limit: int,
    scope: str = "subtree",
) -> list[Any]:
    """Every entry found, up to limit, page after page: Active Directory gives at most 1000 entries per answer
    (MaxPageSize), the rest only through the paged results control. conn.entries holds the last page only."""
    normalized = str(scope or "subtree").strip().lower()
    ldap_scope = SUBTREE
    if normalized in {"base"}:
        ldap_scope = BASE
    elif normalized in {"one", "onelevel", "children"}:
        ldap_scope = LEVEL

    limit = max(1, int(limit or 1))
    entries: list[Any] = []
    cookie: Any = None
    while True:
        conn.search(
            search_base=str(base_dn or "").strip(),
            search_filter=str(search_filter or "").strip(),
            search_scope=ldap_scope,
            attributes=list(attributes or []),
            size_limit=limit,
            paged_size=min(PAGE_SIZE, limit),
            paged_cookie=cookie,
        )
        entries.extend(list(conn.entries or []))
        cookie = (((getattr(conn, "result", None) or {}).get("controls") or {}).get(PAGED_RESULTS) or {}).get("value", {}).get("cookie")
        if not cookie or len(entries) >= limit:
            return entries[:limit]
