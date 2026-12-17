from pathlib import Path

import pytest

from b2s_common import secret_files

ROOT = Path(__file__).resolve().parents[3]


def test_password_read_from_its_file(tmp_path):
    (tmp_path / "db").write_text("s3cret\n")
    (tmp_path / "valkey").write_text("r3dis")
    env = {"DB_PASSWORD_FILE": str(tmp_path / "db"), "VALKEY_PASSWORD_FILE": str(tmp_path / "valkey"),
           "CAPSULE_BROKER_URL": "redis://valkey:6379/2"}
    secret_files.load(env)
    assert env["DB_PASSWORD"] == "s3cret"
    assert env["CAPSULE_BROKER_URL"] == "redis://:r3dis@valkey:6379/2"


def test_a_value_already_given_wins_and_a_url_with_password_is_kept(tmp_path):
    (tmp_path / "db").write_text("from-file")
    env = {"DB_PASSWORD": "given", "DB_PASSWORD_FILE": str(tmp_path / "db"), "VALKEY_PASSWORD": "x/y",
           "CAPSULE_BROKER_URL": "redis://:other@valkey:6379/2"}
    secret_files.load(env)
    assert env["DB_PASSWORD"] == "given"
    assert env["CAPSULE_BROKER_URL"] == "redis://:other@valkey:6379/2"


def test_the_worker_on_another_server_has_its_account_and_tls(tmp_path):
    (tmp_path / "valkey").write_text("w0rker")
    env = {"VALKEY_PASSWORD_FILE": str(tmp_path / "valkey"), "VALKEY_USERNAME": "b2s_worker",
           "CAPSULE_BROKER_URL": "rediss://b2s01.corp.local:6379/2?ssl_ca_certs=/etc/b2s/certs/valkey-ca.pem"}
    secret_files.load(env)
    assert env["CAPSULE_BROKER_URL"] == "rediss://b2s_worker:w0rker@b2s01.corp.local:6379/2?ssl_ca_certs=/etc/b2s/certs/valkey-ca.pem"


def test_only_the_known_names_are_read(tmp_path):
    # LDAP_CA_FILE, B2S_AGENT_CA_FILE… also end in _FILE: they are paths, not secrets
    env = {"LDAP_CA_FILE": str(tmp_path / "ca.pem")}
    secret_files.load(env)
    assert env == {"LDAP_CA_FILE": str(tmp_path / "ca.pem")}


def test_the_5s_module_keeps_the_same_loader():
    # auth, core and the worker share b2s_common; the 5S module (its own repository) keeps a copy of it
    copies = [ROOT / d / "secret_files.py" for d in ("fives-service/app", "fives-scanner/scanner")]
    if not all(path.exists() for path in copies):
        pytest.skip("the 5S module is not next to core-service")
    mine = Path(secret_files.__file__).read_text()
    assert [path.read_text() == mine for path in copies] == [True] * len(copies)
