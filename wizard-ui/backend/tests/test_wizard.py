import base64
import json
import os
import struct
from pathlib import Path
from unittest.mock import patch

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
from fastapi.testclient import TestClient

from backend.app import install, license_keys
from backend.app.license import LicenseError, decode
from backend.app.main import app
from backend.app.migrations_runner import split_statements

os.environ["WIZARD_TOKEN"] = "test-wizard-token"
client = TestClient(app, headers={"X-Wizard-Token": "test-wizard-token"})
PASSWORD = "Str0ng!Password"


def _key(payload: dict, private: Ed25519PrivateKey) -> str:
    # The format of license/issue_license.py (private b2s-fives-module repository)
    body = json.dumps(payload, separators=(",", ":"), sort_keys=True).encode()
    head = struct.pack(">BH", 1, len(body))
    text = base64.b32encode(head + body + private.sign(head + body)).decode().rstrip("=")
    return "B2S-" + "-".join(text[i:i + 5] for i in range(0, len(text), 5))


@pytest.fixture
def issuer(monkeypatch):
    private = Ed25519PrivateKey.generate()
    pem = private.public_key().public_bytes(serialization.Encoding.PEM, serialization.PublicFormat.SubjectPublicKeyInfo).decode()
    monkeypatch.setattr(license_keys, "PUBLIC_KEYS", [pem])
    return private


def _plan(**over):
    plan = {
        "server": {"host": "db", "port": 5432, "user": "postgres", "password": "x"},
        "app": {"db_name": "borntoshare", "logging_db_name": "borntoshare_logging", "user": "b2s_core", "migrate_user": "b2s_migrate"},
        "admin": {"username": "admin", "email": "", "password": PASSWORD},
        "license": None,
        "fives": None,
    }
    plan.update(over)
    return plan


def test_public_keys_are_the_ones_of_the_core():
    core = Path(__file__).resolve().parents[3] / "core-service" / "app" / "core" / "license_keys.py"
    if not core.exists():
        pytest.skip("core-service not next to the wizard")
    namespace: dict = {}
    exec(core.read_text(), namespace)
    assert namespace["PUBLIC_KEYS"] == license_keys.PUBLIC_KEYS


def test_defaults_come_from_env_without_password(monkeypatch):
    monkeypatch.setenv("DB_HOST", "198.51.100.12")
    monkeypatch.setenv("DB_USER", "app_user")
    monkeypatch.setenv("DB_PASSWORD", "secret")
    data = client.get("/api/defaults").json()
    assert data["server"]["host"] == "198.51.100.12"
    assert data["app"] == {"db_name": "borntoshare", "logging_db_name": "borntoshare_logging", "user": "app_user", "migrate_user": "b2s_migrate"}
    assert data["fives"]["db_name"] == "b2s_fives"
    assert "secret" not in json.dumps(data)


def test_license_check(issuer):
    key = _key({"lic": "L1", "cust": "CORP", "feat": ["fives", "later"], "iat": "2026-01-01", "exp": "2099-12-31"}, issuer)
    response = client.post("/api/license/check", json={"key": key.lower().replace("-", " ")})
    assert response.status_code == 200
    data = response.json()
    assert data["customer"] == "CORP"
    assert [(f["key"], f["known"]) for f in data["features"]] == [("fives", True), ("later", False)]


def test_license_refused(issuer):
    other = Ed25519PrivateKey.generate()
    assert client.post("/api/license/check", json={"key": _key({"lic": "L", "cust": "C", "feat": ["fives"]}, other)}).status_code == 400
    assert client.post("/api/license/check", json={"key": "B2S-NOT-A-KEY"}).status_code == 400
    with pytest.raises(LicenseError, match="expiré"):
        decode(_key({"lic": "L", "cust": "C", "feat": ["fives"], "exp": "2020-01-01"}, issuer))
    with pytest.raises(LicenseError, match="aucun module"):
        decode(_key({"lic": "L", "cust": "C", "feat": ["later"]}, issuer))


@pytest.mark.parametrize("over, message", [
    ({"app": {"db_name": "bad-name", "logging_db_name": "l", "user": "u", "migrate_user": "m"}}, "Base de données"),
    ({"app": {"db_name": "a", "logging_db_name": "a", "user": "u", "migrate_user": "m"}}, "propre nom"),
    ({"app": {"db_name": "a", "logging_db_name": "b", "user": "root", "migrate_user": "m"}}, "réservé"),
    ({"app": {"db_name": "a", "logging_db_name": "b", "user": "same", "migrate_user": "same"}}, "propre compte"),
    ({"admin": {"username": "admin", "password": "Admin!Password1"}}, "identifiant"),
    ({"fives": {"db_name": "f", "user": "f"}}, "ne l'ouvre pas"),
    ({"modules": {"governance": False, "fives": False}}, "Modules"),
])
def test_plan_refused(over, message):
    response = client.post("/api/install", json=_plan(**over))
    assert response.status_code == 400
    assert message in response.json()["detail"]


def test_plan_with_module(issuer):
    key = _key({"lic": "L1", "cust": "CORP", "feat": ["fives"]}, issuer)
    fives = {"db_name": "b2s_fives", "user": "b2s_core"}
    with pytest.raises(install.InstallError, match="propre compte"):
        install.validate(_plan(license=key, fives=fives))
    plan = install.validate(_plan(license=key, fives={**fives, "user": "b2s_fives"}))
    assert plan["fives"]["user"] == "b2s_fives" and plan["license"].customer == "CORP"


def test_install_stops_at_the_first_failure(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    plan = install.validate(_plan())
    with patch.object(install, "_databases_and_accounts", return_value=["borntoshare"]), \
         patch.object(install, "run_schema_pack", side_effect=RuntimeError("table x: syntax error")), \
         patch.object(install, "create_local_admin_if_needed") as admin:
        result = install.run(plan)
    assert result["ok"] is False
    assert [(s["key"], s["ok"]) for s in result["steps"]] == [("secrets", True), ("databases", True), ("packs", False)]
    assert "syntax error" in result["steps"][2]["detail"]
    assert "déjà présente" in result["steps"][1]["detail"]  # borntoshare_logging was there
    admin.assert_not_called()
    # The passwords given to the accounts are kept even though the installation stopped after
    assert sorted(p.name for p in tmp_path.iterdir()) == ["b2s_db_core", "b2s_db_migrate"]


def test_install_refuses_without_the_secrets_directory(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path / "missing"))
    with patch.object(install, "_databases_and_accounts") as create:
        result = install.run(install.validate(_plan()))
    assert result["ok"] is False and result["steps"][0]["key"] == "secrets"
    create.assert_not_called()


def test_install_all_steps_writes_the_secrets_and_no_password_on_screen(issuer, tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    key = _key({"lic": "L1", "cust": "CORP", "feat": ["fives"]}, issuer)
    plan = install.validate(_plan(license=key, fives={"db_name": "b2s_fives", "user": "b2s_fives"}))
    given: dict = {}
    with patch.object(install, "_databases_and_accounts", side_effect=lambda server, app, fives, passwords: given.update(passwords) or []), \
         patch.object(install, "run_schema_pack", return_value=40) as schema, patch.object(install, "run_logging_schema_pack", return_value=2), \
         patch.object(install, "run_fives_packs", return_value=2), patch.object(install, "create_local_admin_if_needed"), \
         patch.object(install, "_license") as lic, patch.object(install, "_switch") as switch, patch.object(install, "_check_account") as check:
        result = install.run(plan)
    assert result["ok"] is True
    assert [s["key"] for s in result["steps"]] == ["secrets", "databases", "packs", "admin", "license", "modules", "check"]
    # Both modules: the governance stays on
    assert switch.call_args.args[2:4] == ("governance", True)
    # The packs with the migration account, not the administrator
    assert schema.call_args.args[1]["user"] == "b2s_migrate"
    assert lic.call_args.args[4] == ["fives"]
    assert [c.args[1] for c in check.call_args_list] == ["b2s_core", "b2s_fives"]
    files = {p.name: p for p in tmp_path.iterdir() if p.name.startswith("b2s_")}
    assert sorted(files) == ["b2s_db_core", "b2s_db_fives", "b2s_db_migrate"]
    assert {name: oct(path.stat().st_mode & 0o777) for name, path in files.items()} == dict.fromkeys(files, "0o600")
    assert files["b2s_db_core"].read_text() == given["core"] and len(given["core"]) == 40
    assert len(set(given.values())) == 3
    # The defaults are not repeated: .env needs the server only
    assert result["env"] == [["DB_HOST", "db"]]
    text = json.dumps(result)
    assert all(value not in text for value in given.values()) and PASSWORD not in text


def test_split_statements():
    sql = "-- comment\nCREATE TABLE a (\n  id INT\n);\n\nINSERT INTO a VALUES (1);\nSELECT 1"
    assert split_statements(sql) == ["CREATE TABLE a (\n  id INT\n)", "INSERT INTO a VALUES (1)", "SELECT 1"]


def test_page_and_health():
    assert client.get("/health").json() == {"status": "ok"}
    page = client.get("/")
    assert page.status_code == 200 and "Installation" in page.text
    assert client.get("/static/app.js").status_code == 200


def test_env_lines_only_for_names_other_than_the_defaults(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    plan = install.validate(_plan(app={"db_name": "b2s_prod", "logging_db_name": "borntoshare_logging", "user": "b2s_core", "migrate_user": "b2s_migrate"}))
    with patch.object(install, "_databases_and_accounts", return_value=[]), patch.object(install, "run_schema_pack"), \
         patch.object(install, "run_logging_schema_pack"), patch.object(install, "create_local_admin_if_needed"), patch.object(install, "_check_account"):
        result = install.run(plan)
    assert result["env"] == [["DB_HOST", "db"], ["DB_NAME", "b2s_prod"]]


def test_a_successful_installation_signals_the_watcher(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    with patch.object(install, "_databases_and_accounts", return_value=[]), patch.object(install, "run_schema_pack"), \
         patch.object(install, "run_logging_schema_pack"), patch.object(install, "create_local_admin_if_needed"), patch.object(install, "_check_account"), \
         patch.object(install, "_switch"):
        install.run(install.validate(_plan()))
    assert json.loads((tmp_path / ".installed").read_text()) == {"env": [["DB_HOST", "db"]]}
    assert client.get("/api/deploy").json()["state"] == "waiting"


def test_no_signal_when_the_installation_stops(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    with patch.object(install, "_databases_and_accounts", side_effect=RuntimeError("denied")):
        install.run(install.validate(_plan()))
    assert not (tmp_path / ".installed").exists()


def test_deploy_status_follows_the_phases_of_deploy(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    monkeypatch.setenv("FRONTEND_PUBLIC_ORIGIN", "https://b2s.example")
    (tmp_path / ".deploy-status").write_text('{"state": "running", "phase": "4/6 Services : build + recreate", "phases": ["Secrets", "Paquets SQL", "Point de retour", "Services", "Vérification"]}')
    data = client.get("/api/deploy").json()
    assert (data["state"], data["phase_index"], data["app_url"]) == ("running", 3, "https://b2s.example")
    assert data["phases"][3] == "Services"
    (tmp_path / ".deploy-status").write_text('{"state": "failed", "phase": "Error: build"}')
    (tmp_path / ".deploy.log").write_text("0/4 secrets\nError: build\n")
    data = client.get("/api/deploy").json()
    assert data["state"] == "failed" and data["log"][-1] == "Error: build"
    (tmp_path / ".deploy-status").write_text('{"state": "done", "phase": "BornToShare est démarré", "phases": ["Secrets", "Vérification"]}')
    assert client.get("/api/deploy").json()["phase_index"] == 2


def test_a_5s_only_installation_switches_the_governance_off(issuer, tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    key = _key({"lic": "L1", "cust": "CORP", "feat": ["fives"]}, issuer)
    plan = install.validate(_plan(license=key, modules={"governance": False, "fives": True},
                                  fives={"db_name": "b2s_fives", "user": "b2s_fives"}))
    assert plan["governance"] is False
    with patch.object(install, "_databases_and_accounts", return_value=[]), patch.object(install, "run_schema_pack", return_value=1), \
         patch.object(install, "run_logging_schema_pack", return_value=1), patch.object(install, "run_fives_packs", return_value=1), \
         patch.object(install, "create_local_admin_if_needed"), patch.object(install, "_license"), \
         patch.object(install, "_switch") as switch, patch.object(install, "_check_account"):
        result = install.run(plan)
    assert result["ok"] is True
    switch.assert_called_once()
    assert switch.call_args.args[2:4] == ("governance", False)


def test_the_first_administrator_changes_its_password_at_the_first_sign_in():
    from backend.app import admin_logic
    import inspect

    source = inspect.getsource(admin_logic.create_local_admin_if_needed)
    # Created or synchronised by the wizard: its password is temporary in both cases
    assert source.count("must_change_password") >= 2



# ---- ways to install ------------------------------------------------------------------------------------------

from backend.app import deploy_plan  # noqa: E402

HYBRID_ANNEX = {"mode": "hybrid", "web": {"location": "annex", "server_name": "b2s.corp.local", "https_port": 443,
                                          "cert": "/etc/pki/tls/certs/b2s.crt", "key": "/etc/pki/tls/private/b2s.key"},
                "network": {"web_host": "web01.corp.local", "web_ip": "10.0.0.21", "api_host": "b2s01.corp.local", "auth_port": 8101,
                            "core_port": 8102, "fives_port": 8105, "push": "ssh", "ssh_user": "b2s-deploy", "ssh_key": "~/.ssh/id_ed25519"}}


def test_containers_writes_the_origin_and_the_port():
    plan = install.validate(_plan(deploy={"mode": "containers", "web": {"origin": "https://b2s.corp.local/", "published_port": 3000}}))
    assert deploy_plan.env_lines(plan["deploy"]) == [["B2S_DEPLOY_MODE", "containers"], ["FRONTEND_PUBLIC_ORIGIN", "https://b2s.corp.local"],
                                                     ["FRONTEND_PUBLISHED_PORT", "3000"], ["B2S_WORKER_LOCATION", "local"], ["B2S_CORE_LOCATION", "local"], ["B2S_FIVES_LOCATION", "local"]]


def test_hybrid_on_an_annex_server_writes_the_network_and_no_password():
    plan = install.validate(_plan(deploy=HYBRID_ANNEX))
    env = dict(deploy_plan.env_lines(plan["deploy"]))
    assert env["B2S_DEPLOY_MODE"] == "hybrid" and env["B2S_WEB_LOCATION"] == "annex"
    assert env["FRONTEND_PUBLIC_ORIGIN"] == "https://b2s.corp.local"
    assert (env["B2S_WEB_IP"], env["B2S_API_HOST"], env["B2S_WEB_SSH_USER"]) == ("10.0.0.21", "b2s01.corp.local", "b2s-deploy")
    assert not any("PASSWORD" in name for name in env)


def test_without_a_key_path_the_key_of_the_wizard_is_used():
    # The wizard makes and installs its own key (scripts/remote/ssh-setup.sh): no path to write in .env
    raw = {**HYBRID_ANNEX, "network": {k: v for k, v in HYBRID_ANNEX["network"].items() if k != "ssh_key"}}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert env["B2S_WEB_SSH_USER"] == "b2s-deploy" and "B2S_WEB_SSH_KEY" not in env


def test_native_on_this_server_has_no_network_lines():
    raw = {**HYBRID_ANNEX, "mode": "native", "web": {**HYBRID_ANNEX["web"], "location": "local", "https_port": 8443}}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert env["FRONTEND_PUBLIC_ORIGIN"] == "https://b2s.corp.local:8443"
    assert "B2S_WEB_HOST" not in env and env["B2S_WEB_LOCATION"] == "local"


def test_without_certificate_the_interface_is_published_in_http_by_default():
    # HTTP by default (port 80), HTTPS set later: no certificate, no key, an http:// origin
    raw = {**HYBRID_ANNEX, "mode": "native", "web": {"location": "local", "server_name": "b2s.corp.local", "cert": "", "key": ""}}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert env["FRONTEND_PUBLIC_ORIGIN"] == "http://b2s.corp.local"
    assert (env["B2S_WEB_HTTPS_PORT"], env["B2S_WEB_CERT"], env["B2S_WEB_KEY"]) == ("80", "", "")
    raw["web"]["https_port"] = 8080
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert env["FRONTEND_PUBLIC_ORIGIN"] == "http://b2s.corp.local:8080"


@pytest.mark.parametrize("change, message", [
    ({"mode": "cloud"}, "Type d'installation"),
    ({"web": {**HYBRID_ANNEX["web"], "key": ""}}, "les deux pour HTTPS"),
    ({"web": {**HYBRID_ANNEX["web"], "cert": ""}}, "les deux pour HTTPS"),
    ({"web": {**HYBRID_ANNEX["web"], "https_port": 80}}, "Port 80 avec un certificat"),
    ({"web": {**HYBRID_ANNEX["web"], "cert": "relative/path.crt"}}, "Certificat"),
    ({"web": {**HYBRID_ANNEX["web"], "server_name": "bad name;rm"}}, "Nom d'hôte"),
    ({"network": {**HYBRID_ANNEX["network"], "web_ip": "web01"}}, "Adresse IP"),
    ({"network": {**HYBRID_ANNEX["network"], "ssh_user": "Root User"}}, "Compte SSH"),
    ({"network": {**HYBRID_ANNEX["network"], "core_port": 8101}}, "propre port"),
])
def test_deployment_refused(change, message):
    with pytest.raises(install.InstallError, match=message):
        install.validate(_plan(deploy={**HYBRID_ANNEX, **change}))


@pytest.mark.parametrize("change, message", [
    ({"network": {**HYBRID_ANNEX["network"], "web_host": "localhost"}}, "c'est ce serveur"),
    ({"network": {**HYBRID_ANNEX["network"], "web_ip": "127.0.0.1"}}, "c'est ce serveur"),
])
def test_an_annex_that_is_this_server_is_refused(change, message):
    with pytest.raises(install.InstallError, match=message):
        install.validate(_plan(deploy={**HYBRID_ANNEX, **change}))


@pytest.mark.parametrize("host", ["localhost", "127.0.0.1", "::1"])
def test_postgresql_on_this_server_seen_from_containers_needs_its_name(host):
    for mode in ("containers", "hybrid"):
        deploy = {**HYBRID_ANNEX, "mode": mode} if mode == "hybrid" else {"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000}}
        plan = _plan(deploy=deploy)
        plan["server"]["host"] = host
        with pytest.raises(install.InstallError, match="localhost est le conteneur"):
            install.validate(plan)


def test_postgresql_by_the_address_of_this_server_is_refused_in_containers(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    (tmp_path / ".host-check.json").write_text(json.dumps({"host": "b2s01.corp.local", "addresses": ["198.51.100.20", "10.88.0.1"]}))
    for host in ("198.51.100.20", "b2s01", "B2S01.corp.local"):
        plan = _plan(deploy={"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000}})
        plan["server"]["host"] = host
        with pytest.raises(install.InstallError, match="host.containers.internal"):
            install.validate(plan)


def test_postgresql_on_this_server_by_host_containers_internal_is_accepted(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    (tmp_path / ".host-check.json").write_text(json.dumps({"host": "b2s01.corp.local", "addresses": ["198.51.100.20"]}))
    plan = _plan(deploy={"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000}})
    plan["server"]["host"] = "host.containers.internal"
    assert install.validate(plan)["server"]["host"] == "host.containers.internal"
    # The lake joins PostgreSQL from its own server: not by the name of this host seen from its containers
    analytics = {"location": "remote", "host": "duck01.corp.local", "ip": "192.0.2.51", "ssh_user": "b2s-deploy"}
    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_lake({"location": "remote", "host": "lake01.corp.local", "ip": "192.0.2.52", "ssh_user": "root",
                                   "api_host": "b2s01.corp.local"}, deploy_plan.validate_analytics(analytics), "host.containers.internal")


def test_postgresql_on_this_server_is_fine_without_containers():
    plan = _plan(deploy={**HYBRID_ANNEX, "mode": "native", "web": {**HYBRID_ANNEX["web"], "location": "local"}})
    plan["server"]["host"] = "localhost"
    assert install.validate(plan)["server"]["host"] == "localhost"


def test_the_wizard_sets_neither_the_e_mail_nor_syslog(tmp_path, monkeypatch):
    # Settings of the application (Réglages avancés), not of the installation: no step, no file, no test route
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    with patch.object(install, "_databases_and_accounts", return_value=[]), patch.object(install, "run_schema_pack"), \
         patch.object(install, "run_logging_schema_pack"), patch.object(install, "create_local_admin_if_needed"), patch.object(install, "_check_account"), \
         patch.object(install, "_switch"):
        result = install.run(install.validate(_plan(smtp={"host": "smtp.corp.local"}, syslog={"host": "siem.corp.local"})))
    assert result["ok"] and not any(step["key"] == "settings" for step in result["steps"])
    assert not (tmp_path / ".post-install.json").exists() and not (tmp_path / ".smtp-password").exists()
    assert client.post("/api/smtp/test", json={}).status_code in (404, 405)
    assert client.post("/api/syslog/test", json={}).status_code in (404, 405)


def test_defaults_carry_the_way_of_installing_and_the_host_check(tmp_path, monkeypatch):
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    monkeypatch.setenv("B2S_DEPLOY_MODE", "hybrid")
    monkeypatch.setenv("B2S_WEB_LOCATION", "annex")
    (tmp_path / ".host-check.json").write_text('{"podman": "5.8.2", "node": "22.1.0"}')
    data = client.get("/api/defaults").json()
    assert data["deploy"]["mode"] == "hybrid" and data["deploy"]["web"]["location"] == "annex"
    assert data["host"]["node"] == "22.1.0"


def test_relire_asks_the_host_and_returns_what_it_read(tmp_path, monkeypatch):
    import threading
    import time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    (tmp_path / ".host-check.json").write_text('{"node": "22.1.0"}')

    def host_reads_again():
        # What scripts/after-wizard.sh does on the host: sees the request, runs host-check.sh
        for _ in range(100):
            if (tmp_path / ".host-check.request").exists():
                (tmp_path / ".host-check.request").unlink()
                time.sleep(0.05)
                (tmp_path / ".host-check.json").write_text('{"node": "26.0.1"}')
                return
            time.sleep(0.05)

    threading.Thread(target=host_reads_again).start()
    response = client.post("/api/host-check/refresh", json={})
    assert response.status_code == 200 and response.json()["node"] == "26.0.1"


# ---- the storage of the 5S module: its inventory (DuckDB) and its Parquet lake, each on a server of its own ----

DUCK = {"location": "remote", "host": "duck01.corp.local", "ip": "192.0.2.51", "ssh_user": "b2s-deploy"}
LAKE = {"location": "remote", "host": "lake01.corp.local", "ip": "192.0.2.52", "ssh_user": "root", "dir": "/data/b2s-lake",
        "api_host": "b2s01.corp.local"}


def test_the_5s_storage_stays_with_the_module_unless_servers_are_chosen() -> None:
    from backend.app import deploy_plan

    assert deploy_plan.validate_analytics(None) == {"location": "local"}
    assert deploy_plan.validate_lake(None, {"location": "local"}, "db.corp.local") == {"location": "off"}
    assert deploy_plan.analytics_env_lines({"location": "local"}, "db.corp.local", {"location": "off"}) == []
    duck = deploy_plan.validate_analytics(DUCK)
    assert duck["dir"] == "/var/lib/borntoshare-fives/analytics"
    lake = deploy_plan.validate_lake(LAKE, duck, "pg01.corp.local")
    assert deploy_plan.analytics_env_lines(duck, "pg01.corp.local", lake) == [
        ["B2S_ANALYTICS_HOST", "duck01.corp.local"], ["B2S_ANALYTICS_IP", "192.0.2.51"], ["B2S_ANALYTICS_SSH_USER", "b2s-deploy"],
        ["B2S_ANALYTICS_DIR", "/var/lib/borntoshare-fives/analytics"],
        ["B2S_LAKE_LOCATION", "remote"], ["B2S_LAKE_HOST", "lake01.corp.local"], ["B2S_LAKE_IP", "192.0.2.52"],
        ["B2S_LAKE_SSH_USER", "root"], ["B2S_LAKE_DIR", "/data/b2s-lake"], ["B2S_API_HOST", "b2s01.corp.local"]]


@pytest.mark.parametrize("raw", [
    {"location": "elsewhere"},
    {**DUCK, "host": "localhost"},
    {**DUCK, "ip": "not-an-ip"},
    {**DUCK, "ssh_user": "root; rm -rf"},
    {**DUCK, "dir": "../../etc"},
    {**DUCK, "dir": "/tmp/duck"},
    {**DUCK, "dir": "/data"},
    {**DUCK, "dir": "/data/b2s $(id)"},
])
def test_a_wrong_choice_for_the_5s_inventory_is_refused(raw) -> None:
    from backend.app import deploy_plan

    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_analytics(raw)


def test_the_lake_needs_the_inventory_on_another_server_of_its_own() -> None:
    from backend.app import deploy_plan

    with pytest.raises(deploy_plan.PlanError):   # the inventory with the module: the lake cannot read it
        deploy_plan.validate_lake(LAKE, {"location": "local"}, "pg01.corp.local")
    with pytest.raises(deploy_plan.PlanError):   # the same server as the inventory
        deploy_plan.validate_lake({**LAKE, "host": "duck01.corp.local", "ip": "192.0.2.51"}, deploy_plan.validate_analytics(DUCK), "pg01.corp.local")


def test_the_annex_is_read_by_the_host_and_its_answer_given(monkeypatch, tmp_path) -> None:
    import json as _json
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    seen = {}

    def host() -> None:  # scripts/after-wizard.sh: reads the request, answers with check-annex.sh
        for _ in range(100):
            request = tmp_path / ".annex-check.request"
            if request.exists():
                seen.update(_json.loads(request.read_text()))
                password = tmp_path / ".ssh-password"
                seen["password_file"] = (password.read_text(), oct(password.stat().st_mode & 0o777)) if password.exists() else None
                request.unlink()
                (tmp_path / ".annex-check.json").write_text(_json.dumps({"reachable": True, "host": seen["host"], "node": "26.1.0"}))
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    response = client.post("/api/annex/check", json={"host": "web01.corp.local", "user": "b2s-deploy", "password": "Once-typed-1"})
    assert response.status_code == 200 and response.json()["node"] == "26.1.0"
    # The password reaches the host in its own file (0600), never in the request
    assert seen == {"host": "web01.corp.local", "user": "b2s-deploy", "password_file": ("Once-typed-1", "0o600")}


def test_the_annex_check_without_password_leaves_no_old_one(monkeypatch, tmp_path) -> None:
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    (tmp_path / ".ssh-password").write_text("stale")
    seen = {}

    def host() -> None:
        for _ in range(100):
            request = tmp_path / ".annex-check.request"
            if request.exists():
                seen["password"] = (tmp_path / ".ssh-password").exists()
                request.unlink()
                (tmp_path / ".annex-check.json").write_text('{"reachable": true}')
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    assert client.post("/api/annex/check", json={"host": "web01", "user": "b2s-deploy"}).status_code == 200
    assert seen == {"password": False}


def test_the_annex_check_refuses_odd_values(monkeypatch, tmp_path) -> None:
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    assert client.post("/api/annex/check", json={"host": "web01", "user": "Root User", "password": "x"}).status_code == 422
    assert client.post("/api/annex/check", json={"host": "web01;id", "user": "deploy"}).status_code == 422
    assert client.post("/api/annex/check", json={"host": "web01", "user": "deploy", "password": "two\nlines"}).status_code == 422
    assert not (tmp_path / ".annex-check.request").exists() and not (tmp_path / ".ssh-password").exists()


def test_without_the_link_of_make_wizard_nothing_answers_but_health() -> None:
    stranger = TestClient(app)
    assert stranger.get("/health").status_code == 200
    assert stranger.get("/").status_code == 401
    assert stranger.get("/api/defaults").status_code == 401
    assert stranger.post("/api/server/check", json={"host": "db", "user": "postgres", "password": "x"}).status_code == 401
    assert stranger.get("/?token=wrong").status_code == 401
    assert TestClient(app, headers={"X-Wizard-Token": "wrong"}).get("/api/defaults").status_code == 401


def test_the_link_sets_a_cookie_and_leaves_the_address_bar() -> None:
    visitor = TestClient(app)
    first = visitor.get("/?token=test-wizard-token", follow_redirects=False)
    assert first.status_code == 303 and first.headers["location"] == "/"
    cookie = first.headers["set-cookie"].lower()
    assert "httponly" in cookie and "samesite=strict" in cookie
    assert visitor.get("/").status_code == 200 and visitor.get("/api/defaults").status_code == 200


def test_the_second_reading_of_the_annex_takes_all_its_values_or_none(monkeypatch, tmp_path) -> None:
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    partial = {"host": "web01", "user": "deploy", "name": "b2s.corp.local", "cert": "/etc/pki/b2s.crt"}
    assert client.post("/api/annex/check", json=partial).status_code == 422
    odd = {**partial, "cert_key": "/etc/pki/b2s.key", "ip": "10.0.0.21", "api": "b2s01;id"}
    assert client.post("/api/annex/check", json=odd).status_code == 422
    assert not (tmp_path / ".annex-check.request").exists()


def test_the_server_check_says_when_citext_is_missing_and_what_the_databases_hold(monkeypatch) -> None:
    class _Cur:
        def __init__(self, conn):
            self.conn, self.rows = conn, []

        def execute(self, sql, params=None):
            if "pg_roles" in sql:
                self.rows = [(True, True, True, 170012)]
            elif "server_version" in sql:
                self.rows = [("17.12",)]
            elif "pg_database" in sql:
                self.rows = [("borntoshare",), ("postgres",)]
            elif "pg_available_extensions" in sql:
                self.rows = [(False,)]
            elif "pg_tables" in sql:
                self.rows = [(59,)]

        def fetchone(self):
            return self.rows[0]

        def fetchall(self):
            return self.rows

        def close(self):
            pass

    class _Conn:
        def cursor(self):
            return _Cur(self)

        def close(self):
            pass

    monkeypatch.setattr(install, "get_connection", lambda **_kw: _Conn())
    info = install.check_server({"host": "db", "port": 5432, "user": "postgres", "password": "x"})
    assert info["citext"] is False and info["ready"] is False
    assert info["databases"] == ["borntoshare"] and info["tables"] == {"borntoshare": 59}


# ---- worker on another server ----------------------------------------------------------------------------------------

WORKER = {"location": "remote", "host": "worker01.corp.local", "ip": "10.0.0.31", "ssh_user": "b2s-deploy",
          "api_host": "b2s01.corp.local", "redis_tls": True, "tls_source": "ca"}


def test_containers_with_a_worker_on_another_server_writes_its_lines_and_no_password():
    raw = {"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000}, "worker": WORKER}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert (env["B2S_WORKER_LOCATION"], env["B2S_WORKER_HOST"], env["B2S_WORKER_IP"], env["B2S_API_HOST"]) == \
        ("remote", "worker01.corp.local", "10.0.0.31", "b2s01.corp.local")
    assert (env["B2S_REDIS_TLS"], env["B2S_TLS_SOURCE"], env["B2S_WORKER_SSH_USER"]) == ("1", "ca", "b2s-deploy")
    assert "B2S_TLS_CA_FILE" not in env and not any("PASSWORD" in name for name in env)


def test_the_worker_on_this_server_says_so():
    raw = {"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000}, "worker": {"location": "local"}}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert env["B2S_WORKER_LOCATION"] == "local" and "B2S_WORKER_HOST" not in env


def test_the_pki_of_the_company_needs_its_files():
    pki = {**WORKER, "tls_source": "pki", "ca_file": "/etc/pki/corp-ca.pem", "agent_cert": "/etc/pki/w.pem", "agent_key": "/etc/pki/w.key",
           "redis_cert": "/etc/pki/r.pem", "redis_key": "/etc/pki/r.key"}
    env = dict(deploy_plan.worker_env_lines(deploy_plan.validate_worker(pki)))
    assert (env["B2S_TLS_CA_FILE"], env["B2S_REDIS_TLS_CERT"], env["B2S_WORKER_TLS_KEY"]) == ("/etc/pki/corp-ca.pem", "/etc/pki/r.pem", "/etc/pki/w.key")
    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_worker({**pki, "redis_key": "relative/r.key"})
    # Without TLS for Redis, its certificate is not asked
    plain = {k: v for k, v in pki.items() if not k.startswith("redis_")}
    assert "B2S_REDIS_TLS_CERT" not in dict(deploy_plan.worker_env_lines(deploy_plan.validate_worker({**plain, "redis_tls": False})))


@pytest.mark.parametrize("bad", [{"host": "localhost"}, {"ip": "not-an-ip"}, {"ssh_user": "a b"}, {"api_host": "b2s01;id"}])
def test_a_worker_with_odd_values_is_refused(bad):
    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_worker({**WORKER, **bad})


def test_the_annex_and_the_worker_name_this_server_the_same_way():
    raw = {**HYBRID_ANNEX, "worker": {**WORKER, "api_host": "other.corp.local"}}
    with pytest.raises(install.InstallError):
        install.validate(_plan(deploy=raw))
    env = deploy_plan.env_lines(install.validate(_plan(deploy={**HYBRID_ANNEX, "worker": WORKER}))["deploy"])
    assert [name for name, _ in env].count("B2S_API_HOST") == 1


def test_the_worker_check_goes_through_the_host_with_its_password_apart(monkeypatch, tmp_path) -> None:
    import json as _json
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    seen = {}

    def host() -> None:
        for _ in range(100):
            request = tmp_path / ".worker-check.request"
            if request.exists():
                seen.update(_json.loads(request.read_text()))
                seen["password"] = (tmp_path / ".ssh-password").read_text()
                request.unlink()
                (tmp_path / ".worker-check.json").write_text('{"reachable": true, "podman": "5.6.0"}')
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    response = client.post("/api/worker/check", json={"host": "worker01", "user": "b2s-deploy", "password": "Once-1", "mode": "containers"})
    assert response.status_code == 200 and response.json()["podman"] == "5.6.0"
    assert seen == {"host": "worker01", "user": "b2s-deploy", "mode": "containers", "password": "Once-1"}
    assert client.post("/api/worker/check", json={"host": "worker01", "user": "a;b", "mode": "containers"}).status_code == 422
    assert client.post("/api/worker/check", json={"host": "worker01", "user": "deploy", "mode": "windows"}).status_code == 422


def test_root_is_a_deployment_account_like_any_other():
    # root, or any account with sudo, for every server reached through SSH
    server = {"location": "remote", "host": "b2s01.corp.local", "ip": "192.0.2.30", "ssh_user": "root", "api_host": "b2s00.corp.local"}
    assert deploy_plan.validate_core(server)["ssh_user"] == "root"
    assert deploy_plan.validate_fives_server(server, True)["ssh_user"] == "root"


def test_nothing_of_the_wizard_is_kept_by_the_browser():
    # A new version of the wizard is the one shown; its answers stay out of the cache, refusals included
    assert client.get("/static/app.js").headers["cache-control"] == "no-store"
    assert client.get("/api/defaults").headers["cache-control"] == "no-store"
    assert TestClient(app).get("/").headers["cache-control"] == "no-store"


def test_the_directory_check_goes_through_the_host(monkeypatch, tmp_path) -> None:
    import json as _json
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    seen = {}

    def host() -> None:  # scripts/after-wizard.sh: scripts/ad-check.sh here, and on the worker server
        for _ in range(100):
            request = tmp_path / ".ad-check.request"
            if request.exists():
                seen.update(_json.loads(request.read_text()))
                request.unlink()
                (tmp_path / ".ad-check.json").write_text('{"here": {"dc": {"name": "ad01", "ldaps": true}}, "worker": null}')
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    body = {"dc": "AD01.corp.local", "servers": ["FILER01.corp.local"], "worker_host": "worker01", "worker_user": "b2s-deploy"}
    response = client.post("/api/directory/check", json=body)
    assert response.status_code == 200 and response.json()["here"]["dc"]["ldaps"] is True
    assert seen == body and not (tmp_path / ".ssh-password").exists()
    assert client.post("/api/directory/check", json={"dc": "ad01;id"}).status_code == 422
    assert client.post("/api/directory/check", json={"dc": "ad01", "servers": ["a b"]}).status_code == 422


def test_a_name_is_resolved_by_the_host(monkeypatch, tmp_path) -> None:
    import json as _json
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))

    def host() -> None:  # scripts/after-wizard.sh: getent on the host, not in the container of the wizard
        for _ in range(100):
            request = tmp_path / ".resolve.request"
            if request.exists():
                name = _json.loads(request.read_text())["host"]
                request.unlink()
                (tmp_path / ".resolve.json").write_text(_json.dumps({"host": name, "address": "192.0.2.30"}))
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    assert client.post("/api/resolve", json={"host": "front01.corp.local"}).json() == {"host": "front01.corp.local", "address": "192.0.2.30"}
    assert client.post("/api/resolve", json={"host": "front01;id"}).status_code == 422


def test_the_draft_keeps_the_fields_but_never_a_password(monkeypatch, tmp_path) -> None:
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    assert client.get("/api/draft").json() == {}
    body = {"state": {"mode": "native", "step": 3}, "fields": {"s_host": "pgsql", "k_tls": True, "s_password": "Secret-1", "u_password": "x"}}
    assert client.post("/api/draft", json=body).status_code == 200
    saved = tmp_path / ".wizard-draft.json"
    assert oct(saved.stat().st_mode & 0o777) == "0o600" and "Secret-1" not in saved.read_text()
    assert client.get("/api/draft").json() == {"state": {"mode": "native", "step": 3}, "fields": {"s_host": "pgsql", "k_tls": True}}


def test_the_report_is_given_once_written(monkeypatch, tmp_path) -> None:
    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    assert client.get("/api/report").status_code == 404
    (tmp_path / ".install-report.md").write_text("# BornToShare : rapport d'installation\n")
    response = client.get("/api/report")
    assert response.status_code == 200 and response.text.startswith("# BornToShare")
    assert "attachment" in response.headers["content-disposition"]


# ---- the server of BornToShare elsewhere than the wizard ---------------------------------------------------------------

def test_the_core_on_another_server_writes_its_lines():
    raw = {"mode": "native", "web": {"location": "local", "server_name": "b2s.corp.local", "https_port": 80, "cert": "", "key": ""},
           "core": {"location": "remote", "host": "b2s01.corp.local", "ip": "192.0.2.30", "ssh_user": "b2s-deploy"}}
    env = dict(deploy_plan.env_lines(install.validate(_plan(deploy=raw))["deploy"]))
    assert (env["B2S_CORE_LOCATION"], env["B2S_CORE_HOST"], env["B2S_CORE_IP"], env["B2S_CORE_SSH_USER"]) == \
        ("remote", "b2s01.corp.local", "192.0.2.30", "b2s-deploy")
    local = dict(deploy_plan.env_lines(install.validate(_plan(deploy={**raw, "core": {"location": "local"}}))["deploy"]))
    assert local["B2S_CORE_LOCATION"] == "local" and "B2S_CORE_HOST" not in local


@pytest.mark.parametrize("bad", [{"host": "localhost"}, {"ip": ""}, {"ssh_user": "a;b"}])
def test_a_core_server_with_odd_values_is_refused(bad):
    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_core({"location": "remote", "host": "b2s01", "ip": "192.0.2.30", "ssh_user": "b2s-deploy", **bad})


def test_the_core_check_goes_through_the_host(monkeypatch, tmp_path) -> None:
    import json as _json
    import threading
    import time as _time

    monkeypatch.setenv("SECRETS_DIR", str(tmp_path))
    seen = {}

    def host() -> None:
        for _ in range(100):
            request = tmp_path / ".core-check.request"
            if request.exists():
                seen.update(_json.loads(request.read_text()))
                seen["password"] = (tmp_path / ".ssh-password").read_text()
                request.unlink()
                (tmp_path / ".core-check.json").write_text('{"reachable": true, "redis": "8.1.12"}')
                return
            _time.sleep(0.05)

    threading.Thread(target=host).start()
    response = client.post("/api/core/check", json={"host": "b2s01", "user": "b2s-deploy", "password": "Once-2"})
    assert response.status_code == 200 and response.json()["redis"] == "8.1.12"
    assert seen == {"host": "b2s01", "user": "b2s-deploy", "password": "Once-2"}


# ---- the 5S module on another server -----------------------------------------------------------------------------------

def test_the_5s_module_on_another_server_writes_its_lines():
    server = {"location": "remote", "host": "fives01.corp.local", "ip": "192.0.2.40", "ssh_user": "b2s-deploy", "api_host": "b2s01.corp.local"}
    plan = deploy_plan.validate_deploy({"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000},
                                        "fives_server": server}, fives=True)
    env = dict(deploy_plan.env_lines(plan))
    assert (env["B2S_FIVES_LOCATION"], env["B2S_FIVES_HOST"], env["B2S_FIVES_IP"], env["B2S_API_HOST"]) == \
        ("remote", "fives01.corp.local", "192.0.2.40", "b2s01.corp.local")
    # Without the module, its place is not written
    plan = deploy_plan.validate_deploy({"mode": "containers", "web": {"origin": "https://b2s.corp.local", "published_port": 3000},
                                        "fives_server": server}, fives=False)
    assert dict(deploy_plan.env_lines(plan))["B2S_FIVES_LOCATION"] == "local"
    with pytest.raises(deploy_plan.PlanError):
        deploy_plan.validate_fives_server({**server, "ssh_user": "-x"}, True)


def test_the_database_is_reached_without_any_account():
    import socket
    import threading

    def serve(answer: bytes):
        srv = socket.socket()
        srv.bind(("127.0.0.1", 0))
        srv.listen(1)

        def run():
            conn, _ = srv.accept()
            conn.recv(8)
            conn.sendall(answer)
            conn.close()
            srv.close()
        threading.Thread(target=run, daemon=True).start()
        return srv.getsockname()[1]

    postgres = client.post("/api/db/reach", json={"host": "127.0.0.1", "port": serve(b"N")}).json()
    assert postgres["reachable"] and postgres["postgres"] and postgres["tls"] is False
    other = client.post("/api/db/reach", json={"host": "127.0.0.1", "port": serve(b"H")}).json()
    assert other["reachable"] and not other["postgres"]
    # SSH talks first, and its banner starts with « S »: not PostgreSQL
    other = client.post("/api/db/reach", json={"host": "127.0.0.1", "port": serve(b"SSH-2.0-OpenSSH_9.9\r\n")}).json()
    assert other["reachable"] and not other["postgres"] and "PostgreSQL" in other["error"]
    closed = socket.socket()
    closed.bind(("127.0.0.1", 0))
    port = closed.getsockname()[1]
    closed.close()
    refused = client.post("/api/db/reach", json={"host": "127.0.0.1", "port": port}).json()
    assert not refused["reachable"] and "fermé" in refused["error"]
    assert client.post("/api/db/reach", json={"host": "db;id", "port": 5432}).status_code == 422
