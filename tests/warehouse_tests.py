#!/usr/bin/env python3
"""Warehouse / intraday ETL / reporting tests (final project Part 2): WH-01 .. WH-10.

  warehouse/.venv/bin/python tests/warehouse_tests.py <TARGET_DB>

Run against a schema built by build/build_database.sh, with or without the demo volume
(database/07_demo_data/010_load_demo_volume.sql). Uses its OWN throw-away DuckDB files
(tests/results/wh_test_*.duckdb), never the demo warehouse. Oracle for money: the ODS view
vw_item_recovery (read by the setup account), which is independent of the ETL's SQL.
Output is saved to tests/results/warehouse_<UTC time>.txt like the other suites.
"""
from __future__ import annotations

import dataclasses
import io
import json
import os
import re
import sys
import time
import uuid
from contextlib import redirect_stdout
from datetime import datetime, timezone
from decimal import Decimal
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "warehouse"))
import etl  # noqa: E402
from common import load_settings, mysql_connect  # noqa: E402

if len(sys.argv) != 2 or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", sys.argv[1]):
    sys.exit("usage: tests/warehouse_tests.py <TARGET_DB>")
DB = sys.argv[1]
RESULTS = ROOT / "tests" / "results"
RESULTS.mkdir(parents=True, exist_ok=True)
stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
OUT = RESULTS / f"warehouse_{stamp}.txt"
log_file = open(OUT, "w")


def say(msg: str = "") -> None:
    print(msg)
    log_file.write(msg + "\n")


PASS = FAIL = 0


def ok(name: str) -> None:
    global PASS
    PASS += 1
    say(f"PASS  {name}")


def bad(name: str, detail: str = "") -> None:
    global FAIL
    FAIL += 1
    say(f"FAIL  {name}" + (f" ({detail})" if detail else ""))


def check(name: str, cond: bool, detail: str = "") -> None:
    ok(name) if cond else bad(name, detail)


def step(t: str) -> None:
    say(f"\n## {t}")


base = load_settings()
from common import _load_env_file  # noqa: E402

cfg = _load_env_file(ROOT / "build" / "config.env")
S = dataclasses.replace(base, db_name=DB,
                        dw_path=RESULTS / f"wh_test_{stamp}.duckdb",
                        rpt_path=RESULTS / f"wh_test_rpt_{stamp}.duckdb")
admin = mysql_connect(S, os.environ.get("DB_ADMIN_USER") or cfg.get("DB_ADMIN_USER", "root"),
                      os.environ.get("DB_ADMIN_PASSWORD") or cfg.get("DB_ADMIN_PASSWORD", ""))
recv = mysql_connect(S, "wr_receiving01", S.demo_password)
mgr = mysql_connect(S, "wr_manager01", S.demo_password)


def q(conn, sql, args=None):
    with conn.cursor() as c:
        c.execute(sql, args)
        return c.fetchall()


def call(conn, proc, args):
    with conn.cursor() as c:
        c.callproc(proc, args)
        rows = c.fetchall()
        while c.nextset():
            pass
        return rows


def quiet(fn, *a, **k):
    buf = io.StringIO()
    with redirect_stdout(buf):
        return fn(*a, **k)


def dw(sql, args=None):
    import duckdb

    con = duckdb.connect(str(S.dw_path), read_only=True)
    try:
        return con.execute(sql, args or []).fetchall()
    finally:
        con.close()


def rpt(sql):
    import duckdb

    con = duckdb.connect(str(S.rpt_path), read_only=True)
    try:
        return con.execute(sql).fetchall()
    finally:
        con.close()


ODS_BY_REGION_QTR = """
SELECT COALESCE(r.Code, 'Unassigned'), CONCAT(YEAR(v.CompletionAt), '-Q', QUARTER(v.CompletionAt)),
       COUNT(*), SUM(v.RestockEstimatedValue + v.LiquidationProceeds + v.VendorCashReceived),
       SUM(v.TotalLaborCost + v.TotalPartsCost + v.DisposalCost), SUM(v.NetRecovery)
FROM vw_item_recovery v
JOIN ReturnHeader rh ON rh.ReturnID = v.ReturnID
LEFT JOIN ReferenceValue r ON r.ReferenceValueID = rh.RegionID
WHERE v.CompletionAt IS NOT NULL
GROUP BY 1, 2 ORDER BY 1, 2"""
DW_BY_REGION_QTR = """
SELECT r.region_code, d.quarter_label, COUNT(*), SUM(f.recovery_revenue), SUM(f.recovery_cost), SUM(f.net_recovery)
FROM dw.fact_return_item f JOIN dw.dim_region r ON r.region_key = f.region_key
JOIN dw.dim_date d ON d.date_key = f.completion_date_key
WHERE f.is_complete GROUP BY 1, 2 ORDER BY 1, 2"""


def norm(rows):
    return [(a, b, int(c), Decimal(str(d)).quantize(Decimal("0.01")), Decimal(str(e)).quantize(Decimal("0.01")),
             Decimal(str(f)).quantize(Decimal("0.01"))) for a, b, c, d, e, f in rows]


def reconcile(label: str) -> None:
    ods = norm(q(admin, ODS_BY_REGION_QTR))
    wh = norm(dw(DW_BY_REGION_QTR))
    diff = sorted(set(ods) ^ set(wh))
    check(f"{label}: revenue/cost/profit by region x quarter equal the ODS vw_item_recovery "
          f"({len(ods)} region-quarters)", ods == wh, f"{len(diff)} differing rows, e.g. {diff[:2]}")


say(f"# Warehouse tests on {DB}  ({stamp})")
say(f"# throw-away warehouse: {S.dw_path.name}, reporting: {S.rpt_path.name}")

# ---------------------------------------------------------------------------
step("WH-01  Initial load: every ODS unit and sales month lands in the columnar warehouse")
quiet(etl.cmd_init, S)
r1 = quiet(etl.cmd_sweep, S, 0)
ods_units = q(admin, "SELECT COUNT(*) FROM ReturnItem")[0][0]
ods_sales = q(admin, "SELECT COUNT(*) FROM SalesSummary")[0][0]
check("First sweep is INITIAL (no watermark yet)", r1["sweep_type"] == "INITIAL", r1["sweep_type"])
check(f"fact_return_item rows = ODS ReturnItem rows ({ods_units})",
      dw("SELECT COUNT(*) FROM dw.fact_return_item")[0][0] == ods_units)
check(f"fact_sales_monthly rows = ODS SalesSummary rows ({ods_sales})",
      dw("SELECT COUNT(*) FROM dw.fact_sales_monthly")[0][0] == ods_sales)
check("Watermark recorded = sweep high watermark",
      dw("SELECT last_high_water FROM dw.etl_watermark WHERE source_name = 'ods'")[0][0] == r1["window_to"])
check("Every region code in the ODS has a region dimension member (+ Unassigned)",
      dw("SELECT COUNT(*) FROM dw.dim_region")[0][0]
      == q(admin, "SELECT COUNT(*) FROM ReferenceValue WHERE Domain='Region'")[0][0] + 1)

step("WH-02  Reconciliation with the ODS (independent oracle: vw_item_recovery)")
reconcile("After initial load")
open_ods = q(admin, "SELECT COUNT(*) FROM ReturnItem WHERE CompletionAt IS NULL")[0][0]
check(f"Open units in warehouse = ODS open units ({open_ods})",
      dw("SELECT COUNT(*) FROM dw.fact_return_item WHERE NOT is_complete")[0][0] == open_ods)

# ---------------------------------------------------------------------------
step("WH-03  Intraday incremental sweep extracts ONLY the units changed since the watermark")
time.sleep(1.1)
r_empty = quiet(etl.cmd_sweep, S, 0)
check("A sweep with no ODS changes extracts 0 units", r_empty["items_changed"] == 0, str(r_empty["items_changed"]))
ref = f"WH03-{uuid.uuid4().hex[:6].upper()}"
call(recv, "sp_register_return_with_region",
     (ref, "West", json.dumps([{"sku": "KBD-500", "serial": None, "reason": "Defective", "location": "INT-01"},
                               {"sku": "TOA-300", "serial": None, "reason": "Unwanted", "location": "INT-01"}])))
rid = q(admin, "SELECT ReturnID FROM ReturnHeader WHERE ExternalReference=%s", (ref,))[0][0]
# complete one existing approved-for-restock unit (moves revenue into the current quarter)
cand = q(admin, """SELECT ri.ReturnID, ri.LineNumber, ri.CurrentLocationID FROM ReturnItem ri
                   JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
                   WHERE s.Code = 'ApprovedForRestock' ORDER BY ri.ReturnID LIMIT 1""")
sale = q(admin, "SELECT LocationID FROM Location WHERE LocationCode='SALE-01'")[0][0]
expected = 2
if cand:
    call(recv, "sp_move_item", (cand[0][0], cand[0][1], cand[0][2], sale, "Restock", "WH-03 completion"))
    expected += 1
r3 = quiet(etl.cmd_sweep, S, 0)
check(f"Sweep is INCREMENTAL and extracts exactly the {expected} touched units",
      r3["sweep_type"] == "INCREMENTAL" and r3["items_changed"] == expected, f"{r3['sweep_type']} {r3['items_changed']}")
row = dw("""SELECT r.region_code, s.code FROM dw.fact_return_item f JOIN dw.dim_region r USING (region_key)
            JOIN dw.dim_code s ON s.code_key = f.status_key WHERE f.return_id = ? AND f.line_number = 1""", [rid])
check("New return is in the warehouse with its region (West) and status (AwaitingInspection)",
      row == [("West", "AwaitingInspection")], str(row))
if cand:
    done = dw("SELECT is_complete, completion_date_key IS NOT NULL FROM dw.fact_return_item WHERE return_id=? AND line_number=?",
              [cand[0][0], cand[0][1]])
    check("Completed unit was UPDATED in place (now complete, has a completion date)", done == [(True, True)], str(done))
reconcile("After incremental sweep")

# ---------------------------------------------------------------------------
step("WH-04  Idempotency: re-reading an overlapping window (lookback) creates no duplicates")
before = dw("SELECT COUNT(*), SUM(net_recovery) FROM dw.fact_return_item")[0]
r4 = quiet(etl.cmd_sweep, S, 3600)
after = dw("SELECT COUNT(*), SUM(net_recovery) FROM dw.fact_return_item")[0]
check(f"Lookback sweep re-read {r4['items_changed']} units but row count and totals are unchanged",
      before == after and r4["items_changed"] >= expected, f"{before} -> {after}")
dups = dw("SELECT COUNT(*) FROM (SELECT return_id, line_number FROM dw.fact_return_item GROUP BY 1, 2 HAVING COUNT(*) > 1)")[0][0]
check("No duplicate (ReturnID, LineNumber) in the fact", dups == 0, str(dups))

# ---------------------------------------------------------------------------
step("WH-05  A failed sweep does not move the watermark; the next sweep covers the window")
wm_before = dw("SELECT last_high_water FROM dw.etl_watermark")[0][0]
ref5 = f"WH05-{uuid.uuid4().hex[:6].upper()}"
call(recv, "sp_register_return_with_region",
     (ref5, "Midwest", json.dumps([{"sku": "CHA-400", "serial": None, "reason": "Damaged", "location": "INT-01"}])))
broken = dataclasses.replace(S, etl_password=S.etl_password + "-wrong")
try:
    quiet(etl.cmd_sweep, broken, 0)
    bad("Sweep with a bad ODS credential fails")
except Exception:
    ok("Sweep with a bad ODS credential fails")
check("Watermark unchanged after the failure", dw("SELECT last_high_water FROM dw.etl_watermark")[0][0] == wm_before)
check("Failure is logged in etl_batch with status FAILED",
      dw("SELECT status FROM dw.etl_batch ORDER BY batch_id DESC LIMIT 1")[0][0] == "FAILED")
r5 = quiet(etl.cmd_sweep, S, 0)
check("Next good sweep picks up the change made before the failure",
      dw("SELECT COUNT(*) FROM dw.fact_return_item WHERE external_reference = ?", [ref5])[0][0] == 1)

# ---------------------------------------------------------------------------
step("WH-06  Reporting database (simulated Power BI source) matches the warehouse")
quiet(etl.cmd_refresh, S)
wh_tot = dw("SELECT SUM(recovery_revenue), SUM(net_recovery) FROM dw.fact_return_item WHERE is_complete")[0]
rp_tot = rpt("SELECT SUM(revenue), SUM(profit) FROM rpt.quarterly_region_financials")[0]
check("Sum of rpt.quarterly_region_financials = warehouse totals", tuple(wh_tot) == tuple(rp_tot), f"{wh_tot} vs {rp_tot}")
fr = rpt("SELECT warehouse_batch_id, ods_high_watermark_utc FROM rpt.data_freshness")[0]
check("rpt.data_freshness names the latest successful batch and its watermark",
      fr == (r5["batch_id"], r5["window_to"]), str(fr))
co = rpt("SELECT SUM(revenue) FROM rpt.quarterly_company_financials")[0][0]
check("Company quarterly roll-up equals the region detail", co == rp_tot[0])
import report  # noqa: E402

n_ok = 0
import duckdb  # noqa: E402

rcon = duckdb.connect(str(S.rpt_path), read_only=True)
for qid, _title, sql in report.load_queries():
    try:
        rcon.execute(sql).fetchall()
        n_ok += 1
    except Exception as exc:  # pragma: no cover
        bad(f"Power BI query {qid} runs", str(exc))
rcon.close()
check(f"All {len(report.load_queries())} simulated Power BI queries run against the reporting DB",
      n_ok == len(report.load_queries()))

# ---------------------------------------------------------------------------
step("WH-07  Columnar storage")
cols = dw("""SELECT COUNT(DISTINCT column_name), COUNT(DISTINCT compression)
             FROM pragma_storage_info('dw.fact_return_item') WHERE segment_type <> 'VALIDITY'""")[0]
ncol = dw("SELECT COUNT(*) FROM duckdb_columns() WHERE schema_name='dw' AND table_name='fact_return_item'")[0][0]
check(f"Every fact column ({ncol}) is stored in its own column segments", cols[0] == ncol, str(cols))
check("Column segments are compressed (more than one compression scheme in use)", cols[1] > 1, str(cols))

# ---------------------------------------------------------------------------
step("WH-08  The ETL login is read-only on the ODS")
etl_conn = mysql_connect(S)
for label, sql in [("INSERT into a base table", "INSERT INTO Vendor (VendorName) VALUES ('x')"),
                   ("UPDATE a history table", "UPDATE ReturnItemHistory SET ValidTo = ValidTo LIMIT 1"),
                   ("EXECUTE a workflow procedure", "CALL sp_register_return('WH08', '[]')")]:
    try:
        q(etl_conn, sql)
        bad(f"wr_etl cannot {label}", "statement succeeded")
    except Exception as exc:
        check(f"wr_etl cannot {label}", "denied" in str(exc).lower(), str(exc)[:80])
etl_conn.close()

# ---------------------------------------------------------------------------
step("WH-09  Region capture rules (metadata-driven intake field)")
try:
    call(recv, "sp_register_return_with_region",
         (f"WH09-{uuid.uuid4().hex[:5]}", "Atlantis", json.dumps([{"sku": "KBD-500", "reason": "Defective"}])))
    bad("Unknown region code is rejected", "accepted")
except Exception as exc:
    check("Unknown region code is rejected", "Invalid or inactive region" in str(exc), str(exc)[:80])
ref9 = f"WH09-{uuid.uuid4().hex[:5].upper()}"
call(recv, "sp_register_return", (ref9, json.dumps([{"sku": "KBD-500", "reason": "Defective"}])))
quiet(etl.cmd_sweep, S, 0)
reg = dw("""SELECT r.region_code FROM dw.fact_return_item f JOIN dw.dim_region r USING (region_key)
            WHERE f.external_reference = ?""", [ref9])
check("Legacy two-argument intake still works and lands as region 'Unassigned'", reg == [("Unassigned",)], str(reg))
fld = q(admin, """SELECT FieldType, IndicatorDomain, IsRequired FROM WorkflowActionField
                  WHERE EntityName='ReturnItem' AND ActionCode='REGISTER_RETURN' AND FieldName='region'""")
check("Intake screen region field comes from metadata (indicator, domain Region, required)",
      fld == (("indicator", "Region", 1),), str(fld))

# ---------------------------------------------------------------------------
step("WH-10  Dimension change propagates on the next intraday sweep")
q(admin, "UPDATE Vendor SET ContactName = CONCAT('WH10 ', UTC_TIMESTAMP()) ORDER BY VendorID LIMIT 1")
r10 = quiet(etl.cmd_sweep, S, 0)
check("Sweep reloads dimensions only when their history changed", "vendor" in r10["dims"], r10["dims"])
r11 = quiet(etl.cmd_sweep, S, 0)
check("…and skips them when nothing changed", r11["dims"] == "-", r11["dims"])

for c in (admin, recv, mgr):
    c.close()
for p in (S.dw_path, S.rpt_path):
    if p.exists():
        p.unlink()
say(f"\n## Summary: {PASS} passed, {FAIL} failed")
log_file.close()
print(f"Saved: {OUT}")
sys.exit(1 if FAIL else 0)
