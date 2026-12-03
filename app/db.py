"""MySQL ODS database client with Two-Identity context & structured error mapping."""
from contextlib import contextmanager
from datetime import date, datetime
from decimal import Decimal
import json
from typing import Any

import pymysql
from pymysql.cursors import DictCursor

from .config import Settings


class AppDatabaseError(Exception):
    """Structured error implementing TDD §6.2 & Scorecard Principle 5."""

    def __init__(
        self,
        http_status: int,
        error_class: str,
        mysql_errno: int,
        message: str,
        caller_action: str,
    ) -> None:
        super().__init__(message)
        self.http_status = http_status
        self.error_class = error_class
        self.mysql_errno = mysql_errno
        self.message = message
        self.caller_action = caller_action


def map_mysql_error(exc: pymysql.err.MySQLError) -> AppDatabaseError:
    errno = exc.args[0] if exc.args else 0
    msg = str(exc.args[1]) if len(exc.args) > 1 else str(exc)

    if errno == 50001 or errno == 3819:
        return AppDatabaseError(400, "VALIDATION", errno, msg, "Fix the invalid input field and resubmit.")
    if errno in (50003, 1142, 1143, 1370):
        return AppDatabaseError(403, "FORBIDDEN", errno, msg, "Switch to an authorized role or check entitlements.")
    if errno == 50004:
        return AppDatabaseError(404, "NOT_FOUND", errno, msg, "Verify the identifier and retry.")
    if errno in (50009, 1062, 1451):
        return AppDatabaseError(409, "CONFLICT", errno, msg, "Refresh the record state; the workflow or uniqueness constraint blocked this action.")
    if errno in (1205, 1213):
        return AppDatabaseError(503, "RETRYABLE", errno, msg, "Transient lock contention; safe to retry.")
    if errno == 50500:
        return AppDatabaseError(500, "CRITICAL", errno, msg, "Stop and notify an administrator; configuration or integrity guard triggered.")
    return AppDatabaseError(500, "DATABASE_ERROR", errno, msg, "Inspect application and MySQL logs.")


def serialize_value(val: Any) -> Any:
    if isinstance(val, Decimal):
        return float(val)
    if isinstance(val, (datetime, date)):
        return val.isoformat(sep=" ") if isinstance(val, datetime) else val.isoformat()
    if isinstance(val, (bytes, bytearray)):
        return val.decode("utf-8", errors="replace")
    return val


def serialize_rows(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return [{k: serialize_value(v) for k, v in row.items()} for row in rows]


class DatabaseSession:
    def __init__(self, conn: pymysql.connections.Connection) -> None:
        self.conn = conn

    def query(self, sql: str, params: tuple[Any, ...] = ()) -> list[dict[str, Any]]:
        try:
            with self.conn.cursor() as cur:
                cur.execute(sql, params)
                rows = cur.fetchall() if cur.description else []
                return serialize_rows(list(rows))
        except pymysql.err.MySQLError as exc:
            raise map_mysql_error(exc) from exc

    def call_proc(self, proc_name: str, params: tuple[Any, ...] = ()) -> dict[str, Any]:
        placeholders = ", ".join(["%s"] * len(params))
        sql = f"CALL {proc_name}({placeholders})"
        result_sets: list[list[dict[str, Any]]] = []
        warnings: list[dict[str, Any]] = []
        try:
            with self.conn.cursor() as cur:
                cur.execute(sql, params)
                while True:
                    if cur.description is not None:
                        result_sets.append(serialize_rows(list(cur.fetchall())))
                    if not cur.nextset():
                        break
                cur.execute("SHOW WARNINGS")
                raw_warnings = cur.fetchall() if cur.description else []
                warnings = [
                    {
                        "level": w.get("Level"),
                        "code": w.get("Code"),
                        "message": w.get("Message"),
                    }
                    for w in raw_warnings
                    if str(w.get("Level", "")).lower() == "warning"
                ]
            return {"resultSets": result_sets, "warnings": warnings}
        except pymysql.err.MySQLError as exc:
            raise map_mysql_error(exc) from exc


@contextmanager
def open_service_session(settings: Settings, acting_login: str | None, source: str = "UI"):
    """Open a connection as wr_app_service and bind @wr_on_behalf_of when provided."""
    if not settings.app_db_password:
        raise AppDatabaseError(
            500,
            "CONFIG_ERROR",
            0,
            "WR_APP_PASSWORD / DEMO_PASSWORD is not configured (set it in build/config.env or environment).",
            "Configure build/config.env and restart the App Service.",
        )
    try:
        conn = pymysql.connect(
            host=settings.db_host,
            port=settings.db_port,
            user=settings.app_db_user,
            password=settings.app_db_password,
            database=settings.db_name,
            charset="utf8mb4",
            cursorclass=DictCursor,
            autocommit=True,
        )
    except pymysql.err.MySQLError as exc:
        raise map_mysql_error(exc) from exc

    session = DatabaseSession(conn)
    try:
        if acting_login:
            session.call_proc("sp_set_app_context", (acting_login, source))
        yield session
    finally:
        try:
            if acting_login:
                with conn.cursor() as cur:
                    cur.execute("CALL sp_clear_app_context()")
        except Exception:
            pass
        conn.close()


def dumps_json(data: Any) -> str:
    return json.dumps(data, ensure_ascii=False)
