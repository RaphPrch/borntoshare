"""Advanced Settings › Installation: how this BornToShare is installed, read only.

What make deploy gives core-service (podman-compose.yml, scripts/native/install-services.sh): the version, the way it
runs (containers, hybrid, native), the public address of the interface (HTTP by default, HTTPS once a certificate is
set), where the interface is published, the last deployment. Changing any of it is an operation on the server
(.env, then make deploy): the page shows what to run, never a secret.

The certificate is the one the users get: read from the public address (TLS handshake, nothing verified, nothing
sent), so that it is right whoever publishes the interface (httpd here, an annex server, a proxy).
"""
from __future__ import annotations

import os
import socket
import ssl
from datetime import datetime, timezone
from typing import Any
from urllib.parse import urlsplit

from app.core.config import get_settings

MODES = ("containers", "hybrid", "native")
CERT_TIMEOUT_S = 3.0
# A certificate that expires within this many days is shown as a warning
CERT_WARN_DAYS = 30


def _env(name: str) -> str:
    return (os.getenv(name) or "").strip()


def public_address() -> dict[str, Any]:
    """The public address of the interface and what it tells: HTTP or HTTPS, host, port."""
    origin = _env("FRONTEND_PUBLIC_ORIGIN")
    parts = urlsplit(origin) if origin else None
    if not parts or parts.scheme not in {"http", "https"} or not parts.hostname:
        return {"origin": origin or None, "scheme": None, "host": None, "port": None}
    port = parts.port or (443 if parts.scheme == "https" else 80)
    return {"origin": origin.rstrip("/"), "scheme": parts.scheme, "host": parts.hostname, "port": port}


def read_certificate(host: str, port: int, *, timeout: float = CERT_TIMEOUT_S, now: datetime | None = None) -> dict[str, Any]:
    """The certificate served on host:port, as a browser gets it (subject, issuer, names, expiry). Not verified: this
    is to show it, the browser verifies it. A failure is returned, never raised (the name may not resolve here)."""
    from cryptography import x509
    from cryptography.x509.oid import ExtensionOID, NameOID

    context = ssl.create_default_context()
    context.minimum_version = ssl.TLSVersion.TLSv1_2
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    try:
        with socket.create_connection((host, port), timeout=timeout) as raw:
            with context.wrap_socket(raw, server_hostname=host) as tls:
                der = tls.getpeercert(binary_form=True)
    except (OSError, ssl.SSLError) as exc:
        return {"ok": False, "error": _reason(exc)}
    if not der:
        return {"ok": False, "error": "no certificate served"}
    cert = x509.load_der_x509_certificate(der)

    def _cn(name: x509.Name) -> str:
        values = name.get_attributes_for_oid(NameOID.COMMON_NAME)
        return str(values[0].value) if values else name.rfc4514_string()

    try:
        names = cert.extensions.get_extension_for_oid(ExtensionOID.SUBJECT_ALTERNATIVE_NAME).value.get_values_for_type(x509.DNSName)
    except x509.ExtensionNotFound:
        names = []
    not_after = cert.not_valid_after_utc
    current = now or datetime.now(timezone.utc)
    days_left = (not_after - current).days
    covered = any(_matches(host, name) for name in (names or [_cn(cert.subject)]))
    return {
        "ok": True,
        "subject": _cn(cert.subject),
        "issuer": _cn(cert.issuer),
        "self_signed": cert.subject == cert.issuer,
        "names": list(names)[:20],
        "covers_host": covered,
        "not_after": not_after.replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "days_left": days_left,
        "state": "expired" if days_left < 0 else "expiring" if days_left <= CERT_WARN_DAYS else "valid",
    }


def _reason(exc: BaseException) -> str:
    """Why the certificate could not be read, in a few words (never the exception text: it goes to the browser)."""
    if isinstance(exc, socket.gaierror):
        return "name not resolved from core-service"
    if isinstance(exc, (socket.timeout, TimeoutError)):
        return "no answer"
    if isinstance(exc, ConnectionRefusedError):
        return "connection refused"
    if isinstance(exc, ssl.SSLError):
        return "TLS handshake failed"
    return "unreachable"


def _matches(host: str, name: str) -> bool:
    host, name = host.lower().rstrip("."), name.lower().rstrip(".")
    if name.startswith("*."):
        return host.count(".") == name.count(".") and host.endswith(name[1:])
    return host == name


def installation(setup: dict[str, Any] | None = None) -> dict[str, Any]:
    """The installation as core-service sees it. setup: the state of the first start (completed, steps left)."""
    settings = get_settings()
    mode = _env("B2S_DEPLOY_MODE") or "containers"
    address = public_address()
    web_location = _env("B2S_WEB_LOCATION") or "local"
    published_by = "proxy" if mode == "containers" else ("annex" if web_location == "annex" else "local")
    certificate = None
    if address["scheme"] == "https":
        certificate = read_certificate(address["host"], address["port"])
    return {
        "version": settings.APP_VERSION,
        "mode": mode if mode in MODES else "containers",
        "deployed_at": _env("B2S_DEPLOYED_AT") or None,
        "address": address,
        "web": {
            "published_by": published_by,
            "server_name": _env("B2S_WEB_SERVER_NAME") or address["host"],
            "annex_host": (_env("B2S_WEB_HOST") or None) if published_by == "annex" else None,
        },
        "certificate": certificate,
        "setup": setup or {},
    }
