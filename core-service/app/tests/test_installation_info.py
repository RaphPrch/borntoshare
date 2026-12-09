"""Advanced settings › Installation: the public address, the certificate the users get, the way it runs."""
from __future__ import annotations

import ssl
import threading
from datetime import datetime, timedelta, timezone

import pytest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID

from app.services import installation_info as info


@pytest.mark.parametrize("origin, expected", [
    ("http://b2s.corp.local", ("http", "b2s.corp.local", 80)),
    ("http://b2s.corp.local:8080/", ("http", "b2s.corp.local", 8080)),
    ("https://b2s.corp.local", ("https", "b2s.corp.local", 443)),
    ("https://b2s.corp.local:8443", ("https", "b2s.corp.local", 8443)),
    ("", (None, None, None)),
    ("b2s.corp.local", (None, None, None)),
])
def test_public_address_tells_http_or_https(monkeypatch, origin, expected):
    monkeypatch.setenv("FRONTEND_PUBLIC_ORIGIN", origin)
    address = info.public_address()
    assert (address["scheme"], address["host"], address["port"]) == expected


@pytest.mark.parametrize("host, name, covered", [
    ("b2s.corp.local", "b2s.corp.local", True),
    ("B2S.corp.local", "b2s.corp.local.", True),
    ("b2s.corp.local", "*.corp.local", True),
    ("a.b2s.corp.local", "*.corp.local", False),
    ("other.local", "b2s.corp.local", False),
])
def test_certificate_names(host, name, covered):
    assert info._matches(host, name) is covered


def _tls_server(not_after: datetime, names: list[str], tmp_path):
    """A TLS server on 127.0.0.1 serving a self-signed certificate: its port, and a function to stop it."""
    key = ec.generate_private_key(ec.SECP256R1())
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, names[0])])
    cert = (
        x509.CertificateBuilder().subject_name(subject).issuer_name(subject).public_key(key.public_key())
        .serial_number(x509.random_serial_number())
        .not_valid_before(not_after - timedelta(days=400)).not_valid_after(not_after)
        .add_extension(x509.SubjectAlternativeName([x509.DNSName(n) for n in names]), critical=False)
        .sign(key, hashes.SHA256())
    )
    (tmp_path / "c.pem").write_bytes(cert.public_bytes(serialization.Encoding.PEM))
    (tmp_path / "k.pem").write_bytes(key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()))
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(tmp_path / "c.pem", tmp_path / "k.pem")
    import socket

    listener = socket.socket()
    listener.bind(("127.0.0.1", 0))
    listener.listen(1)
    port = listener.getsockname()[1]

    def serve():
        try:
            conn, _ = listener.accept()
            with context.wrap_socket(conn, server_side=True) as tls:
                tls.recv(1)
        except OSError:
            pass

    thread = threading.Thread(target=serve, daemon=True)
    thread.start()

    def stop():
        listener.close()
        thread.join(timeout=2)

    return port, stop


def test_the_certificate_served_is_read_with_its_expiry(tmp_path):
    now = datetime(2027, 1, 1, tzinfo=timezone.utc)
    port, stop = _tls_server(now + timedelta(days=10), ["b2s.corp.local", "127.0.0.1"], tmp_path)
    try:
        cert = info.read_certificate("127.0.0.1", port, now=now)
    finally:
        stop()
    assert cert["ok"] is True
    assert cert["subject"] == "b2s.corp.local" and cert["self_signed"] is True
    assert cert["days_left"] in (9, 10) and cert["state"] == "expiring"
    assert "b2s.corp.local" in cert["names"]


def test_an_unreachable_address_is_reported_not_raised():
    cert = info.read_certificate("127.0.0.1", 1, timeout=0.5)
    assert cert == {"ok": False, "error": "connection refused"}


def test_installation_in_http_reads_no_certificate(monkeypatch):
    monkeypatch.setenv("FRONTEND_PUBLIC_ORIGIN", "http://b2s.corp.local")
    monkeypatch.setenv("B2S_DEPLOY_MODE", "native")
    monkeypatch.setenv("B2S_WEB_LOCATION", "annex")
    monkeypatch.setenv("B2S_WEB_HOST", "web01.corp.local")
    monkeypatch.setenv("B2S_DEPLOYED_AT", "2026-12-09T10:00:00Z")
    monkeypatch.setattr(info, "read_certificate", lambda *a, **k: pytest.fail("no certificate in HTTP"))
    data = info.installation({"completed": True})
    assert data["mode"] == "native" and data["address"]["scheme"] == "http" and data["certificate"] is None
    assert data["web"] == {"published_by": "annex", "server_name": "b2s.corp.local", "annex_host": "web01.corp.local"}
    assert data["deployed_at"] == "2026-12-09T10:00:00Z" and data["setup"] == {"completed": True}


def test_containers_are_published_by_a_proxy(monkeypatch):
    monkeypatch.delenv("B2S_DEPLOY_MODE", raising=False)
    monkeypatch.setenv("FRONTEND_PUBLIC_ORIGIN", "https://b2s.corp.local")
    monkeypatch.setattr(info, "read_certificate", lambda host, port: {"ok": False, "error": "x", "host": host, "port": port})
    data = info.installation()
    assert data["mode"] == "containers" and data["web"]["published_by"] == "proxy"
    assert data["certificate"] == {"ok": False, "error": "x", "host": "b2s.corp.local", "port": 443}
