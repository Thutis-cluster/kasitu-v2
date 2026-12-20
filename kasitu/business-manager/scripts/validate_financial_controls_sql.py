from pathlib import Path
from pglast import parse_sql

ROOT = Path(__file__).resolve().parents[1]
FILES = (
    ROOT / "financial-controls-phase-1.sql",
    ROOT / "financial-controls-phase-1-assertions.sql",
)

for path in FILES:
    if not path.is_file():
        raise SystemExit(f"FAIL: required SQL file is missing: {path.name}")
    source = path.read_text(encoding="utf-8")
    try:
        statements = parse_sql(source)
    except Exception as exc:
        raise SystemExit(f"FAIL: PostgreSQL parser rejected {path.name}: {exc}") from exc
    if not statements:
        raise SystemExit(f"FAIL: no SQL statements found in {path.name}")
    print(f"PASS: {path.name}: parsed {len(statements)} PostgreSQL statements")
