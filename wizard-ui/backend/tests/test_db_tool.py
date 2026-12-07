"""The database tool of the scripts (make deploy, make reset-admin, make backup): no PostgreSQL client needed."""
import io
from pathlib import Path

import pytest

from backend.app import db_tool
from backend.app.migrations_runner import SQL_DIR, pack_files

ARGS = ["--host", "db.example", "--user", "b2s_migrate", "--password-file"]


def test_packs_keep_the_order_of_the_wizard():
    main = [p.relative_to(SQL_DIR).as_posix() for p in pack_files("main")]
    first_view = next(i for i, name in enumerate(main) if name.startswith("views/"))
    assert main[0].startswith("schema/") and main[-1].startswith("indexes/")
    # The views others depend on come first, in this order (scripts/deploy.sh used to list them the same way)
    assert main[first_view:first_view + 4] == ["views/010_views_base.sql", "views/011_views_context.sql",
                                                 "views/011b_views_effective_access.sql", "views/012_views_dashboard.sql"]
    logging_files = [p.relative_to(SQL_DIR).as_posix() for p in pack_files("logging")]
    assert logging_files and all(name.startswith("logging/") for name in logging_files)


def test_packs_from_another_directory(tmp_path: Path):
    (tmp_path / "schema").mkdir()
    (tmp_path / "schema" / "010_a.sql").write_text("SELECT 1;")
    (tmp_path / "views").mkdir()
    (tmp_path / "views" / "099_z.sql").write_text("SELECT 2;")
    (tmp_path / "views" / "010_views_base.sql").write_text("SELECT 3;")
    assert [p.name for p in pack_files("main", tmp_path)] == ["010_a.sql", "010_views_base.sql", "099_z.sql"]
    with pytest.raises(ValueError):
        pack_files("other", tmp_path)


def test_password_read_from_a_file_only(tmp_path: Path):
    secret = tmp_path / "b2s_db_migrate"
    secret.write_text("S3cret:with\\chars\n")
    assert db_tool.read_password(str(secret)) == "S3cret:with\\chars"
    (tmp_path / "empty").write_text("\n")
    with pytest.raises(db_tool.ToolError):
        db_tool.read_password(str(tmp_path / "empty"))
    with pytest.raises(db_tool.ToolError):
        db_tool.read_password(str(tmp_path / "missing"))


def test_parser_refuses_an_unknown_pack_kind(tmp_path: Path):
    with pytest.raises(SystemExit):
        db_tool.parser().parse_args([*ARGS, str(tmp_path / "pw"), "packs", "borntoshare", "other"])
    args = db_tool.parser().parse_args([*ARGS, str(tmp_path / "pw"), "--port", "5433", "packs", "borntoshare", "main", "logging"])
    assert args.kinds == ["main", "logging"] and args.port == 5433 and args.func is db_tool.cmd_packs


def test_empty_pack_directory_is_refused_before_any_connection(tmp_path: Path, capsys, monkeypatch):
    monkeypatch.setattr(db_tool, "connect", lambda *_a, **_k: pytest.fail("no connection expected"))
    code = db_tool.main([*ARGS, str(tmp_path / "pw"), "--sql-dir", str(tmp_path), "packs", "borntoshare", "fives"])
    assert code == 1 and "Aucun paquet SQL" in capsys.readouterr().err


def test_reset_password_checks_the_account_and_the_rules(tmp_path: Path, capsys, monkeypatch):
    monkeypatch.setattr(db_tool, "connect", lambda *_a, **_k: pytest.fail("no connection expected"))
    assert db_tool.main([*ARGS, "pw", "reset-password", "borntoshare", "bad name"]) == 1
    assert "Nom de compte invalide" in capsys.readouterr().err
    pytest.importorskip("bcrypt")
    monkeypatch.setattr("sys.stdin", io.StringIO("short\n"))
    assert db_tool.main([*ARGS, "pw", "reset-password", "borntoshare", "admin"]) == 1
    assert "nothing changed" in capsys.readouterr().err
    monkeypatch.setattr("sys.stdin", io.StringIO("Admin-Str0ng!Pass\n"))
    assert db_tool.main([*ARGS, "pw", "reset-password", "borntoshare", "admin"]) == 1
    assert "account name" in capsys.readouterr().err


def test_reset_password_hash_and_query(monkeypatch, capsys):
    pytest.importorskip("bcrypt")
    seen = {}

    def scalar(_args, database, sql, params=None):
        seen.update(database=database, sql=sql, params=params)
        return 1

    monkeypatch.setattr(db_tool, "_scalar", scalar)
    monkeypatch.setattr("sys.stdin", io.StringIO("Str0ng!Password\n"))
    assert db_tool.main([*ARGS, "pw", "reset-password", "borntoshare", "jdupont"]) == 0
    assert capsys.readouterr().out.strip() == "1"
    # The account and the hash are parameters of the statement, never pasted into it
    assert seen["database"] == "borntoshare" and "%(account)s" in seen["sql"] and seen["params"]["account"] == "jdupont"
    assert seen["params"]["hash"].startswith("b2s$v=1$bcrypt$$2b$12$")
