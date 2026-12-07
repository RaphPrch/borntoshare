"""The SQL of core-service is PostgreSQL only: functions of MySQL fail at run time (INSTR broke the creation of a
governed folder), and FOR UPDATE on the audit asks a right its account never has (every audit write was refused)."""
import re
from pathlib import Path

APP = Path(__file__).resolve().parents[1]
MYSQL_ONLY = re.compile(r"\b(INSTR|IFNULL|GROUP_CONCAT|DATE_FORMAT|DATE_ADD|DATE_SUB|UNIX_TIMESTAMP|STR_TO_DATE|SUBSTRING_INDEX|"
                        r"FIND_IN_SET|TIMESTAMPDIFF|JSON_UNQUOTE|LOCATE)\s*\(", re.IGNORECASE)


def _code_lines():
    for path in APP.rglob("*.py"):
        if "tests" in path.parts:
            continue
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            stripped = line.strip()
            # Comments and one-line docstrings may name the former MySQL statement
            if stripped.startswith("#") or (stripped.startswith('"""') and stripped.endswith('"""') and len(stripped) > 6):
                continue
            yield path.relative_to(APP), number, line


def test_no_mysql_function_in_the_sql():
    found = [f"{path}:{number}: {line.strip()[:120]}" for path, number, line in _code_lines() if MYSQL_ONLY.search(line)]
    assert not found, "MySQL functions in PostgreSQL SQL:\n" + "\n".join(found)


def test_the_audit_is_never_locked_for_update():
    source = (APP / "services" / "activity_store_db.py").read_text(encoding="utf-8")
    assert not re.search(r"FROM\s+audit_event[^\"]*FOR\s+UPDATE", source, re.IGNORECASE)
    assert "pg_advisory_xact_lock" in source
