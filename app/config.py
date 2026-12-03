"""Configuration loader for the Warehouse Returns Application Service.

Reads DB connection details from environment variables or falls back to
build/config.env (never committing credentials to source control).
"""
from dataclasses import dataclass
from pathlib import Path
import os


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
    app_db_user: str
    app_db_password: str
    app_port: int


def load_settings() -> Settings:
    repo_root = Path(__file__).resolve().parent.parent
    file_env = _load_env_file(repo_root / "build" / "config.env")

    def get(key: str, default: str = "") -> str:
        return os.environ.get(key) or file_env.get(key) or default

    db_host = get("WR_DB_HOST") or get("DB_HOST", "127.0.0.1")
    db_port = int(get("WR_DB_PORT") or get("DB_PORT", "3306"))
    db_name = get("WR_DB_NAME") or get("TARGET_DB", "warehouse_returns_test01")
    app_user = get("WR_APP_USER", "wr_app_service")
    app_pw = get("WR_APP_PASSWORD") or get("DEMO_PASSWORD", "")
    app_port = int(get("WR_APP_PORT", "8000"))

    return Settings(
        db_host=db_host,
        db_port=db_port,
        db_name=db_name,
        app_db_user=app_user,
        app_db_password=app_pw,
        app_port=app_port,
    )
