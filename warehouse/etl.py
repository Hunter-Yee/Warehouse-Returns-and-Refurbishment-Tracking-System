#!/usr/bin/env python3
"""Intraday ODS -> warehouse -> reporting loader (final project Part 2).

  python3 warehouse/etl.py init        create the warehouse schema (idempotent)
  python3 warehouse/etl.py sweep       one incremental watermark sweep ODS -> warehouse
  python3 warehouse/etl.py refresh     rebuild the reporting marts from the warehouse
  python3 warehouse/etl.py run         init + sweep + refresh (what the scheduler runs)
  python3 warehouse/etl.py schedule --every 900   run every 15 minutes during the day
  python3 warehouse/etl.py status      watermarks, recent batches, columnar storage evidence
  python3 warehouse/etl.py reset       delete both DuckDB files (next run is an INITIAL load)

How the intraday sweep works
  Every core ODS table has a temporal history table (<Table>History) written by triggers in
  the same transaction as the change, with ValidFrom = UTC_TIMESTAMP(6) of the change.
  ValidFrom is indexed (ix_*h_valid_from) precisely so it can be the warehouse watermark.

  1. Open a consistent read-only snapshot on the ODS and read hi = UTC_TIMESTAMP(6).
  2. lo = last successful watermark - lookback (default 300 s). The lookback re-reads a short
     overlap because ValidFrom is the statement time, not the commit time: a transaction that
     wrote before the previous watermark but committed after it is caught by the next sweep.
     Re-reading is harmless because the load is an idempotent upsert by business key.
  3. Changed returned units = keys in ReturnItemHistory, WorkOrderHistory, VendorClaimHistory
     and ReturnHeaderHistory with lo < ValidFrom <= hi. Only those units are extracted (their
     CURRENT state from the base tables) and upserted into fact_return_item; a unit that no
     longer exists is deleted. Same for SalesSummary -> fact_sales_monthly.
  4. Dimensions are small: they are fully reloaded only when their history shows a change.
  5. Watermark, batch log and facts commit in ONE DuckDB transaction: a failed sweep leaves
     the previous watermark, so the next sweep simply covers the window again.
"""
from __future__ import annotations

import argparse
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import SQL_DIR, Settings, load_settings, mysql_connect, print_table  # noqa: E402

EPOCH = datetime(1970, 1, 1)
DEFAULT_LOOKBACK = 300


def utcnow() -> datetime:
    """Naive UTC timestamp (the ODS stores UTC_TIMESTAMP(6) values without a zone)."""
    return datetime.now(timezone.utc).replace(tzinfo=None)


SOURCE = "ods"  # one watermark for the whole ODS subject area (single consistent snapshot)

# Units touched by any change in [lo, hi]. ChangedAt = the latest ValidFrom touching the unit.
ITEM_EXTRACT_SQL = """
WITH changed AS (
  SELECT ReturnID, LineNumber, MAX(ValidFrom) AS ChangedAt FROM ReturnItemHistory
   WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s GROUP BY ReturnID, LineNumber
  UNION ALL
  SELECT ReturnID, LineNumber, MAX(ValidFrom) FROM WorkOrderHistory
   WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s GROUP BY ReturnID, LineNumber
  UNION ALL
  SELECT ReturnID, LineNumber, MAX(ValidFrom) FROM VendorClaimHistory
   WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s GROUP BY ReturnID, LineNumber
  UNION ALL
  SELECT ri.ReturnID, ri.LineNumber, MAX(h.ValidFrom) FROM ReturnHeaderHistory h
   JOIN ReturnItem ri ON ri.ReturnID = h.ReturnID
   WHERE h.ValidFrom > %(lo)s AND h.ValidFrom <= %(hi)s GROUP BY ri.ReturnID, ri.LineNumber
), k AS (
  SELECT ReturnID, LineNumber, MAX(ChangedAt) AS ChangedAt FROM changed GROUP BY ReturnID, LineNumber
)
SELECT k.ReturnID, k.LineNumber, k.ChangedAt,
       ri.ReturnID IS NOT NULL AS StillExists,
       rh.ExternalReference, rh.RegionID, ri.ProductID, p.VendorID,
       ri.ReturnReasonID, ri.ItemStatusID, ri.ApprovedOutcomeID, vc.ClaimStatusID,
       rh.ReceivedAt, ri.ApprovedAt, ri.CompletionAt,
       COALESCE(ri.RestockEstimatedValue, 0), COALESCE(ri.LiquidationProceeds, 0),
       CASE WHEN cs.Code = 'Settled' THEN COALESCE(vc.SettlementAmount, 0) ELSE 0 END,
       COALESCE(wo.Labor, 0), COALESCE(wo.Parts, 0), COALESCE(ri.DisposalCost, 0),
       COALESCE(wo.Orders, 0)
FROM k
LEFT JOIN ReturnItem ri ON ri.ReturnID = k.ReturnID AND ri.LineNumber = k.LineNumber
LEFT JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
LEFT JOIN Product p ON p.ProductID = ri.ProductID
LEFT JOIN VendorClaim vc ON vc.ReturnID = ri.ReturnID AND vc.LineNumber = ri.LineNumber
LEFT JOIN ReferenceValue cs ON cs.ReferenceValueID = vc.ClaimStatusID
LEFT JOIN (
  SELECT w.ReturnID, w.LineNumber, SUM(w.TotalLaborCost) AS Labor, SUM(w.TotalPartsCost) AS Parts,
         COUNT(*) AS Orders
  FROM WorkOrder w JOIN k ON k.ReturnID = w.ReturnID AND k.LineNumber = w.LineNumber
  GROUP BY w.ReturnID, w.LineNumber
) wo ON wo.ReturnID = k.ReturnID AND wo.LineNumber = k.LineNumber
"""
ITEM_STAGE_COLS = (
    "return_id INTEGER, line_number SMALLINT, changed_at TIMESTAMP, still_exists BOOLEAN, "
    "external_reference VARCHAR, region_id INTEGER, product_id INTEGER, vendor_id INTEGER, "
    "reason_id INTEGER, status_id INTEGER, outcome_id INTEGER, claim_status_id INTEGER, "
    "received_at TIMESTAMP, approved_at TIMESTAMP, completion_at TIMESTAMP, "
    "restock DECIMAL(12,2), liquidation DECIMAL(12,2), vendor_cash DECIMAL(12,2), "
    "labor DECIMAL(12,2), parts DECIMAL(12,2), disposal DECIMAL(12,2), orders INTEGER"
)

SALES_EXTRACT_SQL = """
WITH k AS (
  SELECT ProductID, CalendarMonth, MAX(ValidFrom) AS ChangedAt FROM SalesSummaryHistory
   WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s GROUP BY ProductID, CalendarMonth
)
SELECT k.ProductID, k.CalendarMonth, k.ChangedAt, s.ProductID IS NOT NULL, s.UnitsSold, s.SourceReference
FROM k LEFT JOIN SalesSummary s ON s.ProductID = k.ProductID AND s.CalendarMonth = k.CalendarMonth
"""

DIM_CHANGE_SQL = """
SELECT 'code' AS dim, COUNT(*) FROM ReferenceValueHistory WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s
UNION ALL SELECT 'product', COUNT(*) FROM ProductHistory WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s
UNION ALL SELECT 'vendor', COUNT(*) FROM VendorHistory WHERE ValidFrom > %(lo)s AND ValidFrom <= %(hi)s
"""


def dw_connect(s: Settings, read_only: bool = False):
    import duckdb

    s.dw_path.parent.mkdir(parents=True, exist_ok=True)
    return duckdb.connect(str(s.dw_path), read_only=read_only)


def cmd_init(s: Settings) -> None:
    con = dw_connect(s)
    con.execute((SQL_DIR / "dw_schema.sql").read_text())
    # Calendar 2024-2030 (covers the demo data plus head room). Idempotent.
    con.execute("""
        INSERT INTO dw.dim_date
        SELECT CAST(strftime(d, '%Y%m%d') AS INTEGER), d::DATE, year(d), quarter(d),
               year(d) || '-Q' || quarter(d), month(d), strftime(d, '%Y-%m'), monthname(d),
               dayname(d), dayofweek(d) IN (0, 6)
        FROM range(DATE '2024-01-01', DATE '2031-01-01', INTERVAL 1 DAY) t(d)
        WHERE CAST(strftime(d, '%Y%m%d') AS INTEGER) NOT IN (SELECT date_key FROM dw.dim_date)
    """)
    con.close()
    print(f"Warehouse schema ready: {s.dw_path}")


def _reload_dims(my, con) -> None:
    with my.cursor() as c:
        c.execute("SELECT ReferenceValueID, Domain, Code, Description, IsActive FROM ReferenceValue")
        codes = c.fetchall()
        c.execute("SELECT VendorID, VendorName, IsActive FROM Vendor")
        vendors = c.fetchall()
        c.execute("SELECT ProductID, SKU, Description, VendorID, SerialRequired, IsActive FROM Product")
        products = c.fetchall()
    con.execute("DELETE FROM dw.dim_code")
    con.executemany("INSERT INTO dw.dim_code VALUES (?, ?, ?, ?, ?)", [(r[0], r[1], r[2], r[3], bool(r[4])) for r in codes])
    con.execute("DELETE FROM dw.dim_region")
    con.execute("INSERT INTO dw.dim_region VALUES (0, 'Unassigned', 'Region not captured', TRUE)")
    con.execute("""INSERT INTO dw.dim_region
                   SELECT code_key, code, description, is_active FROM dw.dim_code WHERE domain = 'Region'""")
    con.execute("DELETE FROM dw.dim_vendor")
    con.executemany("INSERT INTO dw.dim_vendor VALUES (?, ?, ?)", [(r[0], r[1], bool(r[2])) for r in vendors])
    con.execute("DELETE FROM dw.dim_product")
    con.executemany("INSERT INTO dw.dim_product VALUES (?, ?, ?, ?, ?, ?)",
                    [(r[0], r[1], r[2], r[3], bool(r[4]), bool(r[5])) for r in products])


def cmd_sweep(s: Settings, lookback: int = DEFAULT_LOOKBACK, quiet: bool = False) -> dict:
    con = dw_connect(s)
    con.execute((SQL_DIR / "dw_schema.sql").read_text())
    row = con.execute("SELECT last_high_water FROM dw.etl_watermark WHERE source_name = ?", [SOURCE]).fetchone()
    sweep_type = "INCREMENTAL" if row else "INITIAL"
    lo = (row[0] - timedelta(seconds=lookback)) if row else EPOCH
    batch_id = con.execute("SELECT nextval('dw.seq_etl_batch')").fetchone()[0]
    started = utcnow()
    t0 = time.perf_counter()

    # ---- Extract: one consistent, read-only snapshot of the ODS ----
    my = None
    try:
        my = mysql_connect(s)
        with my.cursor() as c:
            c.execute("SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ")
            c.execute("START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY")
            c.execute("SELECT UTC_TIMESTAMP(6)")
            hi = c.fetchone()[0]
            params = {"lo": lo, "hi": hi}
            c.execute(DIM_CHANGE_SQL, params)
            dim_changes = {d: n for d, n in c.fetchall()}
            dims_needed = sweep_type == "INITIAL" or any(dim_changes.values())
            c.execute(ITEM_EXTRACT_SQL, params)
            items = c.fetchall()
            c.execute(SALES_EXTRACT_SQL, params)
            sales = c.fetchall()
        extract_secs = time.perf_counter() - t0

        # ---- Load: one DuckDB transaction (facts + dims + watermark + batch log) ----
        con.execute("BEGIN TRANSACTION")
        try:
            con.execute(
                "INSERT INTO dw.etl_batch (batch_id, sweep_type, started_at, window_from, window_to, "
                "lookback_seconds, status) VALUES (?, ?, ?, ?, ?, ?, 'RUNNING')",
                [batch_id, sweep_type, started, lo, hi, lookback],
            )
            dims_reloaded = ""
            if dims_needed:
                _reload_dims(my, con)  # same consistent ODS snapshot as the facts
                dims_reloaded = "code,region,product,vendor"

            con.execute(f"CREATE OR REPLACE TEMP TABLE stg_item ({ITEM_STAGE_COLS})")
            if items:
                con.executemany(f"INSERT INTO stg_item VALUES ({', '.join(['?'] * 22)})",
                                [tuple(bool(v) if i == 3 else v for i, v in enumerate(r)) for r in items])
            con.execute("""DELETE FROM dw.fact_return_item f USING stg_item s
                           WHERE f.return_id = s.return_id AND f.line_number = s.line_number""")
            deleted = con.execute("SELECT COUNT(*) FROM stg_item WHERE NOT still_exists").fetchone()[0]
            con.execute("""
                INSERT INTO dw.fact_return_item
                SELECT s.return_id, s.line_number, s.external_reference,
                       COALESCE(s.region_id, 0), s.product_id, s.vendor_id, s.reason_id, s.status_id,
                       s.outcome_id, s.claim_status_id,
                       CAST(strftime(s.received_at, '%Y%m%d') AS INTEGER),
                       CAST(strftime(s.approved_at, '%Y%m%d') AS INTEGER),
                       CAST(strftime(s.completion_at, '%Y%m%d') AS INTEGER),
                       s.received_at, s.completion_at, s.completion_at IS NOT NULL,
                       CASE WHEN s.completion_at IS NOT NULL THEN date_diff('day', s.received_at, s.completion_at) END,
                       s.orders,
                       s.restock, s.liquidation, s.vendor_cash, s.labor, s.parts, s.disposal,
                       s.restock + s.liquidation + s.vendor_cash,
                       s.labor + s.parts + s.disposal,
                       s.restock + s.liquidation + s.vendor_cash - s.labor - s.parts - s.disposal,
                       s.changed_at, ?, ?
                FROM stg_item s WHERE s.still_exists
            """, [batch_id, utcnow()])
            upserted = len(items) - deleted

            con.execute("CREATE OR REPLACE TEMP TABLE stg_sales (product_id INTEGER, month DATE, changed_at TIMESTAMP, "
                        "still_exists BOOLEAN, units INTEGER, src VARCHAR)")
            if sales:
                con.executemany("INSERT INTO stg_sales VALUES (?, ?, ?, ?, ?, ?)",
                                [(r[0], r[1], r[2], bool(r[3]), r[4], r[5]) for r in sales])
            con.execute("""DELETE FROM dw.fact_sales_monthly f USING stg_sales s
                           WHERE f.product_key = s.product_id
                             AND f.month_date_key = CAST(strftime(s.month, '%Y%m%d') AS INTEGER)""")
            con.execute("""INSERT INTO dw.fact_sales_monthly
                           SELECT product_id, CAST(strftime(month, '%Y%m%d') AS INTEGER), units, src, changed_at, ?, ?
                           FROM stg_sales WHERE still_exists""", [batch_id, utcnow()])
            sales_upserted = sum(1 for r in sales if r[3])

            con.execute("""INSERT INTO dw.etl_watermark VALUES (?, ?, ?, ?)
                           ON CONFLICT (source_name) DO UPDATE SET last_high_water = excluded.last_high_water,
                             last_batch_id = excluded.last_batch_id, updated_at = excluded.updated_at""",
                        [SOURCE, hi, batch_id, utcnow()])
            con.execute("""UPDATE dw.etl_batch SET finished_at = ?, items_extracted = ?, items_upserted = ?,
                             items_deleted = ?, sales_upserted = ?, dims_reloaded = ?, status = 'SUCCEEDED',
                             message = ? WHERE batch_id = ?""",
                        [utcnow(), len(items), upserted, deleted, sales_upserted, dims_reloaded,
                         f"extract {extract_secs:.2f}s, total {time.perf_counter() - t0:.2f}s", batch_id])
            con.execute("COMMIT")
        except Exception:
            con.execute("ROLLBACK")
            raise
    except Exception as exc:
        # Record the failure outside the rolled-back transaction; the watermark is unchanged.
        try:
            con.execute(
                "INSERT INTO dw.etl_batch (batch_id, sweep_type, started_at, finished_at, window_from, window_to, "
                "lookback_seconds, status, message) VALUES (?, ?, ?, ?, ?, ?, ?, 'FAILED', ?)",
                [batch_id, sweep_type, started, utcnow(), lo, locals().get("hi", started), lookback, str(exc)[:500]],
            )
        finally:
            con.close()
            if my is not None:
                my.close()
        raise
    my.close()
    con.close()
    result = {"batch_id": batch_id, "sweep_type": sweep_type, "window_from": lo, "window_to": hi,
              "items_changed": len(items), "items_upserted": upserted, "items_deleted": deleted,
              "sales_upserted": sales_upserted, "dims": dims_reloaded or "-",
              "seconds": round(time.perf_counter() - t0, 2)}
    if not quiet:
        print(f"Sweep #{batch_id} {sweep_type}: ODS window ({_ts(lo)}, {_ts(hi)}] UTC, lookback {lookback}s")
        print(f"  changed units extracted: {len(items)}  upserted: {upserted}  deleted: {deleted}")
        print(f"  sales months upserted: {sales_upserted}  dimensions reloaded: {dims_reloaded or 'none (no change)'}")
        print(f"  elapsed: {result['seconds']}s")
    return result


def cmd_refresh(s: Settings, quiet: bool = False) -> None:
    import duckdb

    if not s.dw_path.exists():
        sys.exit("No warehouse yet: run `etl.py sweep` first")
    t0 = time.perf_counter()
    s.rpt_path.parent.mkdir(parents=True, exist_ok=True)
    con = duckdb.connect(str(s.rpt_path))
    con.execute(f"ATTACH '{s.dw_path}' AS wh (READ_ONLY)")
    con.execute("BEGIN TRANSACTION")
    con.execute((SQL_DIR / "reporting_build.sql").read_text())
    con.execute("COMMIT")
    tables = con.execute("""SELECT table_name, estimated_size FROM duckdb_tables()
                            WHERE database_name = current_database() AND schema_name = 'rpt' ORDER BY 1""").fetchall()
    con.execute("DETACH wh")
    con.close()
    if not quiet:
        print(f"Reporting database refreshed in {time.perf_counter() - t0:.2f}s: {s.rpt_path}")
        print("  marts: " + ", ".join(f"rpt.{t}({n})" for t, n in tables))


def cmd_status(s: Settings) -> None:
    if not s.dw_path.exists():
        sys.exit("No warehouse yet: run `etl.py run`")
    con = dw_connect(s, read_only=True)
    print("Watermark")
    q = con.execute("SELECT source_name, last_high_water, last_batch_id, updated_at FROM dw.etl_watermark")
    print_table([d[0] for d in q.description], q.fetchall())
    print("\nRecent batches")
    q = con.execute("""SELECT batch_id, sweep_type, window_from, window_to, items_extracted AS extracted,
                              items_upserted AS upserted, items_deleted AS deleted, sales_upserted AS sales,
                              dims_reloaded AS dims, status, message
                       FROM dw.etl_batch ORDER BY batch_id DESC LIMIT 8""")
    print_table([d[0] for d in q.description], q.fetchall())
    print("\nWarehouse row counts")
    q = con.execute("""SELECT 'fact_return_item' AS table_name, COUNT(*) AS rows FROM dw.fact_return_item
                       UNION ALL SELECT 'fact_sales_monthly', COUNT(*) FROM dw.fact_sales_monthly
                       UNION ALL SELECT 'dim_product', COUNT(*) FROM dw.dim_product
                       UNION ALL SELECT 'dim_region', COUNT(*) FROM dw.dim_region
                       UNION ALL SELECT 'dim_code', COUNT(*) FROM dw.dim_code
                       UNION ALL SELECT 'dim_date', COUNT(*) FROM dw.dim_date""")
    print_table([d[0] for d in q.description], q.fetchall())
    print("\nColumnar storage evidence: fact_return_item is stored column by column, each column")
    print("in its own compressed segments (DuckDB pragma_storage_info)")
    q = con.execute("""SELECT column_name, string_agg(DISTINCT compression, ', ') AS compression,
                              COUNT(DISTINCT row_group_id) AS row_groups, COUNT(*) AS segments
                       FROM pragma_storage_info('dw.fact_return_item')
                       WHERE segment_type <> 'VALIDITY'
                       GROUP BY column_name, column_id ORDER BY column_id""")
    print_table([d[0] for d in q.description], q.fetchall())
    con.close()


def cmd_run(s: Settings, lookback: int) -> None:
    cmd_init(s)
    cmd_sweep(s, lookback)
    cmd_refresh(s)


def cmd_schedule(s: Settings, every: int, lookback: int, count: int | None) -> None:
    """Intraday scheduler: sweep + refresh every N seconds (Ctrl+C to stop).

    In production this is a cron / Task Scheduler entry, e.g. every 15 minutes 06:00-22:00:
      */15 6-22 * * *  cd <repo> && python3 warehouse/etl.py run
    """
    cmd_init(s)
    n = 0
    print(f"Intraday schedule: every {every}s (lookback {lookback}s). Ctrl+C to stop.")
    try:
        while count is None or n < count:
            n += 1
            print(f"\n[{utcnow():%Y-%m-%d %H:%M:%S} UTC] run {n}")
            try:
                cmd_sweep(s, lookback)
                cmd_refresh(s)
            except Exception as exc:  # keep the schedule alive; the watermark did not move
                print(f"  FAILED: {exc} (watermark unchanged; next run retries the window)")
            if count is None or n < count:
                time.sleep(every)
    except KeyboardInterrupt:
        print("\nSchedule stopped.")


def cmd_reset(s: Settings) -> None:
    for p in (s.dw_path, s.rpt_path, Path(str(s.dw_path) + ".wal"), Path(str(s.rpt_path) + ".wal")):
        if p.exists():
            p.unlink()
            print(f"deleted {p}")


def _ts(v) -> str:
    return "start" if v == EPOCH else str(v)


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("init", "refresh", "status", "reset"):
        sub.add_parser(name)
    for name in ("sweep", "run"):
        p = sub.add_parser(name)
        p.add_argument("--lookback", type=int, default=DEFAULT_LOOKBACK, help="overlap seconds re-read each sweep")
    p = sub.add_parser("schedule")
    p.add_argument("--every", type=int, default=900, help="seconds between intraday runs (default 900 = 15 min)")
    p.add_argument("--lookback", type=int, default=DEFAULT_LOOKBACK)
    p.add_argument("--count", type=int, default=None, help="stop after N runs (default: run until Ctrl+C)")
    a = ap.parse_args()
    s = load_settings()
    if a.cmd == "init":
        cmd_init(s)
    elif a.cmd == "sweep":
        cmd_sweep(s, a.lookback)
    elif a.cmd == "refresh":
        cmd_refresh(s)
    elif a.cmd == "run":
        cmd_run(s, a.lookback)
    elif a.cmd == "schedule":
        cmd_schedule(s, a.every, a.lookback, a.count)
    elif a.cmd == "status":
        cmd_status(s)
    elif a.cmd == "reset":
        cmd_reset(s)


if __name__ == "__main__":
    main()
