"""Shared settings and connections for the warehouse tools.

Reads the same build/config.env as the build script and the app service (never committed).
ODS access uses the read-only wr_etl login (role wr_role_etl: SELECT on base + history
tables only). Overrides: WR_DB_HOST, WR_DB_PORT, WR_DB_NAME, WR_ETL_USER, WR_ETL_PASSWORD,
WR_DW_PATH, WR_RPT_PATH.
"""
from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
WAREHOUSE_DIR = Path(__file__).resolve().parent
SQL_DIR = WAREHOUSE_DIR / "sql"


def _load_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        k, v = line.split("=", 1)
        values[k.strip()] = v.strip().strip('"').strip("'")
    return values


@dataclass(frozen=True)
class Settings:
    db_host: str
    db_port: int
    db_name: str
    etl_user: str
    etl_password: str
    demo_password: str
    dw_path: Path
    rpt_path: Path


def load_settings() -> Settings:
    file_env = _load_env_file(REPO_ROOT / "build" / "config.env")

    def get(key: str, default: str = "") -> str:
        return os.environ.get(key) or file_env.get(key) or default

    data_dir = WAREHOUSE_DIR / "data"
    return Settings(
        db_host=get("WR_DB_HOST") or get("DB_HOST", "127.0.0.1"),
        db_port=int(get("WR_DB_PORT") or get("DB_PORT", "3306")),
        db_name=get("WR_DB_NAME") or get("TARGET_DB", "warehouse_returns_test01"),
        etl_user=get("WR_ETL_USER", "wr_etl"),
        etl_password=get("WR_ETL_PASSWORD") or get("DEMO_PASSWORD"),
        demo_password=get("DEMO_PASSWORD"),
        dw_path=Path(get("WR_DW_PATH") or data_dir / "warehouse.duckdb"),
        rpt_path=Path(get("WR_RPT_PATH") or data_dir / "reporting.duckdb"),
    )


def mysql_connect(s: Settings, user: str | None = None, password: str | None = None):
    import pymysql

    return pymysql.connect(
        host=s.db_host,
        port=s.db_port,
        user=user or s.etl_user,
        password=password if password is not None else s.etl_password,
        database=s.db_name,
        autocommit=True,
        charset="utf8mb4",
    )


def print_table(columns: list[str], rows: list[tuple], max_rows: int | None = None) -> None:
    """Plain-text grid, readable in a terminal during the demo."""
    shown = rows if max_rows is None else rows[:max_rows]

    def fmt(v) -> str:
        if v is None:
            return ""
        if isinstance(v, float):
            return f"{v:,.2f}"
        try:
            from decimal import Decimal

            if isinstance(v, Decimal):
                return f"{v:,.2f}"
        except ImportError:  # pragma: no cover
            pass
        if isinstance(v, int) and not isinstance(v, bool):
            return f"{v:,}" if abs(v) >= 10000 else str(v)
        return str(v)

    cells = [[fmt(v) for v in r] for r in shown]
    widths = [len(c) for c in columns]
    for r in cells:
        for i, c in enumerate(r):
            widths[i] = max(widths[i], len(c))
    numeric = [all(_is_num(r[i]) for r in shown if r[i] is not None) and bool(shown) for i in range(len(columns))]
    line = "+" + "+".join("-" * (w + 2) for w in widths) + "+"
    print(line)
    print("| " + " | ".join(c.ljust(w) for c, w in zip(columns, widths)) + " |")
    print(line)
    for r in cells:
        print("| " + " | ".join((c.rjust(w) if numeric[i] else c.ljust(w)) for i, (c, w) in enumerate(zip(r, widths))) + " |")
    print(line)
    if max_rows is not None and len(rows) > max_rows:
        print(f"... {len(rows) - max_rows} more rows")


def _is_num(v) -> bool:
    from decimal import Decimal

    return isinstance(v, (int, float, Decimal)) and not isinstance(v, bool)
