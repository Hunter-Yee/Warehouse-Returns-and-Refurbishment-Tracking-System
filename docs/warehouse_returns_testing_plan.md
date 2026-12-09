# Warehouse Returns and Refurbishment Tracking System

Testing Plan, final project version 1.0
Rajdeep Villuri and Hunter Yee | Database Systems Implementations | December 2026

**Baseline:** [FRD 3.0](warehouse_returns_frd_simplified_v2_1.md), [ERD tabs 01–05](warehouse_returns_erd_v2_1.md), [TDD 2.0](warehouse_returns_technical_design.md). The requirement → implementation → test mapping is in the [Traceability Matrix](traceability_matrix.md).

## 1. Purpose and scope

This plan defines how we verify both final-project flows and the midterm database underneath them:

| Area | In scope |
| --- | --- |
| ODS (MySQL 8.4) | Schema, constraints, workflow procedures, triggers, roles and grants, history (audit) tables, metadata tables, region capture (FR-01 … FR-15, FR-19, FR-21, FR-22) |
| Application service + GUI | Dashboard, drill-down, paged grids, metadata-driven screens, audit trail screen, two identities (FR-16 … FR-21) |
| Warehouse + reporting | Columnar load, intraday watermark sweeps, reporting marts, simulated Power BI queries, demo volume (FR-23 … FR-26) |

Out of scope: browser compatibility beyond current Chrome/Safari, load testing beyond the measured volumes in section 8, and Power BI itself (simulated by `warehouse/report.py`, as the assignment allows).

## 2. Test levels and suites

All automated suites print `PASS` / `FAIL` per check, end with a summary line, and save their output to `tests/results/<suite>_<UTC time>.txt`. A suite is green only with **0 failed**.

| Suite | File | Level | Checks | Oracle (what "correct" is compared against) |
| --- | --- | --- | --- | --- |
| Acceptance | `tests/acceptance_tests.sh` | Database integration (as role logins) | 123 (AC-01 … AC-11) | FRD worked examples (e.g. 10/200 = 5%, $60 + $5 − $15 = $50) and expected rejections |
| Audit trail | `tests/audit_trail_tests.sh` | Database integration | 66 | History rows, transaction IDs and grid rows expected for a scripted workflow; rejected attempts audited after rollback |
| Metadata and context | `tests/metadata_and_context_tests.sh` | Database integration | 25 | Metadata rows and two-identity attribution |
| **App service API** | `tests/app_api_tests.py` | System (HTTP, as the GUI calls it) | 26 (API-01 … API-07) | Direct ODS queries by the setup account |
| **Warehouse** | `tests/warehouse_tests.py` | Integration (ODS → warehouse → reporting) | 32 (WH-01 … WH-10) | ODS view `vw_item_recovery`. It is independent of the ETL SQL, so the reconciliation is a real cross-check |
| Build validation | `database/05_validation/*.sql` (run by the build) | Smoke | object and seed counts, RQ-01 … RQ-05 | Expected counts in the scripts |
| Manual GUI | section 7 of this plan | Acceptance (human) | MT-01 … MT-08 | Expected screen behaviour |
| Performance | `database/06_performance/` and section 8 | Non-functional | EXPLAIN ANALYZE, timings | Recorded baselines |

## 3. Environment

| Item | Version / setting |
| --- | --- |
| MySQL | 8.4.11 Community (local, `127.0.0.1:3307` on the test laptop), UTC server time zone |
| Python | 3.15 with `warehouse/requirements.txt` (duckdb, pymysql) and `app/requirements.txt` (fastapi, uvicorn, pymysql) in `warehouse/.venv` |
| DuckDB | 2.0.1 (embedded; warehouse and reporting files) |
| Build | `build/build_database.sh` from a release tag, or the same manifest run locally |
| Credentials | `build/config.env` (not committed): admin account, `DEMO_PASSWORD` for the `wr_*` logins, `TARGET_DB` |

Every automated suite runs against a **fresh** schema built from the manifest. The warehouse suite uses its own throw-away DuckDB files and never touches the demo warehouse.

## 4. Entry and exit criteria

**Entry:**
- The build completes with 18 base tables and 17 history tables.
- The validation scripts report the expected seed counts: 6 users, 5 roles, 55 reference values, 3 vendors, 5 products, 7 locations, 5 returns, 7 units, 5 sales rows, 39 transitions, 51 action fields, 106 entitlements.

**Exit (ready to present):**
- All five automated suites pass with 0 failures on a fresh build.
- The warehouse suite also passes on the build loaded with demo volume.
- MT-01 … MT-08 have been executed at the rehearsal.
- The demo script in `warehouse/README.md` has been run end to end.

## 5. Test data

| Data set | Source | Used by |
| --- | --- | --- |
| Baseline seed | `database/04_seed/*.sql`: 5 returns / 7 units, one per region | All database suites (fresh build) |
| Suite-local records | Created by each suite with unique references (`AC01-…`, `WH03-…`, `API05-…`) | The suite that creates them |
| Demo volume | `database/07_demo_data/010_load_demo_volume.sql`: 6,000 returns / ~13,000 units, 2025-Q1 → today, 5 regions, repairs, claims, 23 months of sales | Warehouse suite (volume run), API suite, manual GUI tests, presentation |
| Intraday activity | `warehouse/simulate_activity.py` (real procedures as staff logins) | Demo and manual WH checks |
| Performance volume | `database/06_performance/010_load_scale_data.sql` (50,000 returns) | Performance tests only, scratch schema |

All data is fictional.

## 6. Automated test catalogue (what each section proves)

### 6.1 Database suites (midterm, extended)

| Section | Checks | FRs |
| --- | --- | --- |
| AC-01 Intake | Multi-unit intake; duplicate / unknown / missing-serial rejections; **concurrent intake of the same serial: exactly one succeeds**; direct INSERT denied | FR-01, FR-02 |
| AC-02 … AC-04 | Inspection types, approvals, repair orders, restock eligibility | FR-03 … FR-06, FR-13, FR-14 |
| AC-05 | Movement trigger, stale source, forced error and killed-transaction rollback; the forced error leaves exactly one `REJECTED` audit row | FR-07, FR-11 |
| AC-06 … AC-09 | Claims, search, RQ-01 … RQ-05 with the FRD's worked numbers | FR-08 … FR-10, FR-12 |
| AC-10, AC-11 | Administration, audit capture, reference-value guards | FR-11, FR-15 |
| Audit trail 1–8 | History capture, shared transaction ID, grid view, paged search with redaction, append-only, rollback leaves no history, admin changes audited | FR-11, FR-20 |
| Audit trail 9 | Rejected attempts: a deliberate failure leaves exactly one append-only `REJECTED` AuditLog row (who, procedure, attempted values, SQLSTATE/message, both identities) and no business or history change | FR-11 |
| Metadata 1–5 | Indicator metadata order and live additions; role-scoped workflow metadata; two identities and anti-spoofing; disabled transition rejected; direct bypass blocked by trigger; dashboard and paged grid procedures | FR-16 … FR-19, FR-21 |

### 6.2 App service API suite (`tests/app_api_tests.py`)

| ID | Checks | FRs |
| --- | --- | --- |
| API-01 | Service reports `wr_app_service` as its identity; a request without an acting user is refused | FR-21 |
| API-02 | Dashboard open and received-today counts equal the ODS; Manager sees financial tiles, Receiving gets them redacted | FR-16 |
| API-03 | Page 1 = 25 rows with TotalRows = open units; page 2 is a separate load with different rows; status drill-down returns only that status, with the correct total; page size > 200 rejected; a row opens the unit detail | FR-17, FR-18 |
| API-04 | Intake form fields equal the `WorkflowActionField` rows; region is an indicator bound to `Region`; drop-down options come from `ReferenceValue` in DisplayOrder; Inspector is not offered intake | FR-19 |
| API-05 | Intake via the app stores the region; history shows `wr_receiving01` via `wr_app_service`, source UI; an unknown region is rejected; an Inspector cannot register | FR-21, FR-22 |
| API-06 | Audit search by reference returns events with who and when; the as-of snapshot reproduces the intake state; the current snapshot shows the later state; non-Managers get a redacted trail; master-data history is paged | FR-20 |
| API-07 | GUI page is served | FR-16 |

### 6.3 Warehouse suite (`tests/warehouse_tests.py`)

| ID | Checks | FRs |
| --- | --- | --- |
| WH-01 | INITIAL sweep; fact rows = ODS units; sales rows = ODS; watermark = sweep high water; every region has a dimension member | FR-23 |
| WH-02 | Revenue / cost / profit by **region × quarter** equal `vw_item_recovery`; open units equal the ODS | FR-23, FR-25 |
| WH-03 | Empty sweep extracts 0. After a new return and one completion, the next sweep extracts **exactly** those units, updates the completed unit in place, and still reconciles | FR-24 |
| WH-04 | Overlapping (lookback) re-read leaves row count and totals unchanged; no duplicate keys | FR-24 |
| WH-05 | Sweep with a bad credential fails; watermark unchanged; FAILED batch logged; next sweep recovers the change | FR-24 |
| WH-06 | Reporting marts total exactly to the warehouse; freshness names the latest batch; company roll-up equals region detail; all 10 PB queries run | FR-25 |
| WH-07 | Every fact column is stored in its own compressed column segments | FR-23 |
| WH-08 | `wr_etl` cannot INSERT, UPDATE history, or EXECUTE | FR-23 |
| WH-09 | Unknown region rejected; legacy intake → `Unassigned`; region field metadata is correct | FR-22 |
| WH-10 | A vendor change reloads dimensions; the next sweep with no change skips them | FR-24 |

## 7. Manual GUI tests (run at rehearsal, record pass/fail)

Start the app (`uvicorn app.main:app`) against the demo build and open `http://127.0.0.1:8000`.

| ID | Steps | Expected | FRs |
| --- | --- | --- | --- |
| MT-01 | Act as `wr_manager01`; open Dashboard | Tiles show non-zero open, received today, completed today, overdue, work orders, claims and both financial tiles | FR-16 |
| MT-02 | Click "Awaiting Inspection" | Grid filtered to that status. The header total equals the tile. Scrolling loads further pages smoothly (watch the network panel: one request per page of 25) | FR-17, FR-18 |
| MT-03 | Click a grid row | Unit detail with inspections, work orders, movements and the actions allowed for the role | FR-17, FR-19 |
| MT-04 | Act as `wr_receiving01`; open Intake | Header shows External Reference **and Origin Region** (drop-down of the 5 regions); line fields: SKU, serial, reason, location. Submitting without a region shows the required-field message | FR-19, FR-22 |
| MT-05 | As Administrator, add a return reason; return to Intake | The new reason appears in the drop-down without restart or code change | FR-19 |
| MT-06 | As Administrator, deactivate APPROVE_LIQUIDATE; act as Manager on an AwaitingDecision unit | The Liquidate button is gone; re-activate and it returns | FR-19 |
| MT-07 | Audit Trail tab: search the reference registered in MT-04 | Timeline lists every change with who, what and when; the as-of snapshot shows an earlier state; as Receiving, money columns are redacted | FR-20 |
| MT-08 | Act as `wr_receiving01` on Dashboard | Financial tiles are not shown | FR-16, FR-09 |

## 8. Performance and volume (measured)

| Measurement (MySQL 8.4.11 / DuckDB 2.0.1, test laptop) | Result |
| --- | --- |
| Demo volume load (6,000 returns, 13,027 units, history included) | about 2 s |
| Initial warehouse load (13,027 units + 115 sales months + dimensions) | 3.0 s |
| Intraday sweep after a simulated slice of activity (94 changed units) | 0.04 s |
| Empty sweep (no ODS changes) | 0.02 s |
| Reporting refresh (7 marts) | 0.02 s |
| Simulated Power BI queries PB-01 … PB-10 | 0.5 – 3 ms each |
| ODS paged grid / audit search at 50,000 returns | see `database/06_performance/README.md` (EXPLAIN ANALYZE) |

## 9. Defects found and fixed during final-project testing

| # | Found by | Defect | Fix |
| --- | --- | --- | --- |
| D-1 | Fresh build | `050_history_triggers.sql` line 8 read `DELIMITER ` (the `$$` was lost), so a fresh build failed at that file | Restored `DELIMITER $$`; regenerated with `tools/generate_history_sql.py`, whose header comment was aligned so regeneration is clean |
| D-2 | AC-01 concurrent intake (intermittent, about 1 in 10) | After waiting on the Product lock, the open-serial check used a consistent snapshot and missed the other session's committed unit, so both intakes succeeded | The open-serial check is now a locking read (`FOR UPDATE`); 25/25 concurrent runs correct |
| D-3 | WH-05 | A sweep that failed while connecting to the ODS was not logged as FAILED | Connection moved inside the failure handler |
| D-4 | First reporting refresh | Integer overflow building month keys from small-integer date parts | `dim_date` year/quarter/month widened to INTEGER |
| D-5 | API-06 (test defect) | Test read `ChangedByLogin`; the audit grid column is `ChangedBy` | Test corrected |

## 10. Running the full regression

```bash
# fresh schema (official): bash build/build_database.sh <owner> <repo> <tag> <db>
export PATH=<mysql bin>:$PATH
bash tests/acceptance_tests.sh <db>
bash tests/audit_trail_tests.sh <db>
bash tests/metadata_and_context_tests.sh <db>
warehouse/.venv/bin/python tests/app_api_tests.py <db>
warehouse/.venv/bin/python tests/warehouse_tests.py <db>
# volume run
mysql ... --database=<db> < database/07_demo_data/010_load_demo_volume.sql
warehouse/.venv/bin/python tests/warehouse_tests.py <db>
warehouse/.venv/bin/python tests/app_api_tests.py <db>
```

## 11. Latest results

| Suite | Fresh build | With demo volume |
| --- | --- | --- |
| Acceptance | 123 passed, 0 failed, 1 skipped (version stamp: skipped only when the schema is not built by `build_database.sh`) | — |
| Audit trail | 66 passed, 0 failed | — |
| Metadata and context | 25 passed, 0 failed | — |
| App service API | 26 passed, 0 failed | 26 passed, 0 failed |
| Warehouse | 32 passed, 0 failed | 32 passed, 0 failed |

Result files are in `tests/results/`.
