# Data Warehouse & Reporting (Final Project Part 2)

```
MySQL ODS (row store)                DuckDB warehouse (columnar)        DuckDB reporting DB          "Power BI"
 base tables + <T>History  ──sweep──▶  dw.fact_return_item   ──refresh──▶  rpt.quarterly_region_…  ◀── report.py
 (ValidFrom = watermark)    intraday   dw.fact_sales_monthly                 rpt.quarterly_company_…      (PB-01..PB-10)
                                       dw.dim_* , etl_watermark, etl_batch   rpt.open_pipeline, …
```

| Piece | File | What it is |
|---|---|---|
| Warehouse schema | `sql/dw_schema.sql` | Star schema: `fact_return_item` (one row per returned unit, accumulating snapshot), `fact_sales_monthly`, `dim_date / dim_region / dim_product / dim_vendor / dim_code`, plus `etl_watermark` and `etl_batch` |
| Intraday loader | `etl.py` | Watermark sweep ODS → warehouse, then reporting refresh. `init / sweep / refresh / run / schedule / status / reset` |
| Reporting DB | `sql/reporting_build.sql` | Separate DuckDB file of pre-aggregated marts that Power BI would read |
| Power BI simulation | `sql/powerbi_queries.sql`, `report.py` | 10 named queries (PB-01 … PB-10), e.g. quarterly revenue & profit by region |
| Intraday activity | `simulate_activity.py` | Makes realistic ODS changes through the real stored procedures (staff logins) |
| Demo volume | `../database/07_demo_data/010_load_demo_volume.sql` | 6,000 returns / ~13,000 units, 2025-Q1 → today, 5 regions |
| Tests | `../tests/warehouse_tests.py` | WH-01 … WH-10 (32 checks), reconciled against the ODS view `vw_item_recovery` |

## Why DuckDB

The assignment asks for **columnar storage**. MySQL's InnoDB is a row store, and MySQL's columnar engine (HeatWave) is only on Oracle Cloud. DuckDB is an embedded columnar database: each column is stored in its own compressed segments (`etl.py status` prints them), aggregate queries read only the columns they need, and it is a single file with no server to run during the demo.

## Revenue and profit

Same rules as the ODS view `vw_item_recovery`, so the warehouse and the app dashboard agree:

* **revenue** = restock estimated value + liquidation proceeds + settled vendor-claim cash
* **cost** = repair labor + repair parts + disposal cost
* **profit** = revenue − cost (net recovery), recognised in the quarter the unit was **completed**
* **region** = `ReturnHeader.RegionID` (ReferenceValue domain `Region`), captured on the intake screen; returns without one report as `Unassigned`.

## How the intraday (watermark) sweep works

Every core ODS table has a history table written by triggers in the same transaction, with `ValidFrom = UTC_TIMESTAMP(6)` and an index on `ValidFrom`. Each sweep:

1. opens one consistent, read-only ODS snapshot as `wr_etl` and reads `hi = UTC_TIMESTAMP(6)`;
2. sets `lo = previous watermark − lookback` (default 300 s). `ValidFrom` is the statement time, not the commit time, so the overlap catches transactions that committed late. Re-reading is harmless because loads are upserts by business key;
3. finds the units touched in `(lo, hi]` in `ReturnItemHistory`, `WorkOrderHistory`, `VendorClaimHistory`, and `ReturnHeaderHistory`. It then extracts only those units' **current** state and upserts them, deleting units that no longer exist. It does the same for `SalesSummary`;
4. reloads the small dimensions only if their history changed;
5. commits facts, dimensions, watermark and the `etl_batch` log row in **one** DuckDB transaction. If a sweep fails, it is logged as `FAILED` and the watermark does not move, so the next sweep covers the same window again.

In production this is a scheduled job, e.g. every 15 minutes during the working day: `*/15 6-22 * * * python3 warehouse/etl.py run`. `etl.py schedule --every 900` does the same in a terminal.

## Setup (once)

```bash
python3 -m venv warehouse/.venv
warehouse/.venv/bin/pip install -r warehouse/requirements.txt -r app/requirements.txt
```

The tools read `build/config.env` (`DB_HOST`, `DB_PORT`, `TARGET_DB`, `DEMO_PASSWORD`). The ETL logs in as **`wr_etl`**, a read-only account with SELECT on base and history tables only. The build creates and unlocks it with the other demo logins. DuckDB files go to `warehouse/data/`, which is ignored by Git.

## Live demo script

```bash
# 0. ODS: build (build/build_database.sh), then load demo volume once
mysql ... --database=<TARGET_DB> < database/07_demo_data/010_load_demo_volume.sql

PY=warehouse/.venv/bin/python
# 1. Initial load + reporting refresh
$PY warehouse/etl.py run
$PY warehouse/report.py PB-01 PB-02 PB-03          # quarterly revenue/profit by region
# 2. The business day continues (or use the GUI: register a return, approve, move to exit)
$PY warehouse/simulate_activity.py
# 3. Intraday incremental sweep: only the touched units are extracted
$PY warehouse/etl.py run
$PY warehouse/report.py PB-04 PB-10                # current quarter moved; freshness = new batch
$PY warehouse/etl.py status                        # watermark, batch log, columnar segments
```

Other options: `report.py --list` lists the queries, and `report.py --csv out/` exports each result the way a BI dataset refresh would.

## Tests

```bash
warehouse/.venv/bin/python tests/warehouse_tests.py <TARGET_DB>
```

The tests use their own throw-away DuckDB files. They check the initial load, reconciliation with `vw_item_recovery` by region × quarter, incremental extraction of exactly the touched units, idempotent re-reads, failure handling (watermark unchanged), reporting-vs-warehouse totals, all PB queries, columnar segments, the read-only ETL account, region rules, and dimension change detection.
