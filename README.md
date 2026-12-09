# CS437 Project

## Warehouse Returns and Refurbishment Tracking System

Rajdeep Villuri and Hunter Yee

Current design: **FRD 3.0, ERD (tabs 01–05) and Technical Design 2.0**, final project, December 2026. The ODS has **18 tables** (15 business + 3 metadata), plus **17 history tables** that keep every version of every row for the audit trail. A DuckDB warehouse and reporting database are fed from it intraday. WorkOrder uses the composite key `(ReturnID, LineNumber, WorkOrderNumber)`; the number is local to each returned item.

## Current documents

- [Functional requirements](docs/warehouse_returns_frd_simplified_v2_1.md)
- [Technical design and normalization](docs/warehouse_returns_technical_design.md)
- [Editable draw.io ER diagram](docs/warehouse_returns_erd_v2_1.drawio) - five tabs in one file (04 and 05 added for the final project)
- [Warehouse workflow SVG](docs/warehouse_returns_erd_v2_1_workflow.svg)
- [Users and reference data SVG](docs/warehouse_returns_erd_v2_1_support.svg)
- [Audit history and build stamp SVG](docs/warehouse_returns_erd_v2_1_history.svg)
- [ER diagram explanation and attribute dictionary](docs/warehouse_returns_erd_v2_1.md)
- [Audit trail design (history tables, grid view, search procedure, rejected attempts)](docs/audit_trail_design.md)
- [Testing Plan (final project)](docs/warehouse_returns_testing_plan.md)
- [Traceability Matrix: FR → implementation → tests](docs/traceability_matrix.md)
- [Metadata, region and app service SVG (ERD tab 04)](docs/warehouse_returns_erd_v2_1_metadata.svg)
- [Data warehouse and reporting SVG (ERD tab 05)](docs/warehouse_returns_erd_v2_1_warehouse.svg)
- [Scaled performance testing and results](database/06_performance/README.md)
- [Midterm readiness checklist](planning/warehouse_returns_midterm_readiness_checklist.md)
- [Midterm feedback: resolution, evidence and answers to the professor's questions](docs/midterm_feedback_resolution.md)
- [Build Script Demo Video](https://youtu.be/ivnjOL8iWFI)

Present tab 01 (Warehouse workflow) first; tab 02 contains users, roles, audit, reference values and attribute examples. Both tabs belong to the same system. `NULL` means a field may be empty until applicable; it is not an unfinished placeholder.

## Final project: application and data warehouse

- **Part 1, ODS → App Service → GUI:** [`app/`](app/README.md) (FastAPI + metadata-driven GUI: dashboard, paged drill-down, audit trail screen).
- **Part 2, Data warehouse and reporting:** [`warehouse/`](warehouse/README.md). This is a columnar DuckDB warehouse loaded intraday from the ODS by a watermark sweep on the history tables' `ValidFrom`. It feeds a reporting database, and simulated Power BI queries (PB-01 … PB-10) report quarterly revenue and profit by region. The live demo script is in that README.
- **Demo volume:** [`database/07_demo_data/010_load_demo_volume.sql`](database/07_demo_data/010_load_demo_volume.sql) loads 6,000 returns / ~13,000 units across 8 quarters and 5 regions. Run it after the build, because it is not in the manifest.
- **Region:** `ReturnHeader.RegionID` (ReferenceValue domain `Region`) is captured on the intake screen through the `WorkflowActionField` metadata. It is written by `sp_register_return_with_region`; the original two-argument `sp_register_return` still works and records no region.
- **Read-only ETL login:** `wr_etl` (role `wr_role_etl`) has SELECT on base and history tables only. The build unlocks it with the other demo logins.
- **Tests:** `tests/app_api_tests.py <TARGET_DB>` (API-01 … API-07) and `tests/warehouse_tests.py <TARGET_DB>` (WH-01 … WH-10), in addition to the existing three suites; see the [Testing Plan](docs/warehouse_returns_testing_plan.md).

## Earlier requirements and feedback

The original [FRD](docs/archive/FRD.md), [PDF](docs/archive/warehouse_returns_functional_requirements.pdf) and [professor feedback](docs/FRD_Feedback.md) are retained for history. Earlier FRD versions are in `docs/archive/`; professor feedback remains in `docs/`. Use the current documents linked above for ongoing design and implementation.

# Building and Running the Database Build

## Prerequisites
- **Operating Systems & Shell**: Windows with Git Bash, or macOS/Linux with Terminal (Bash 3.2+).
- **Git**: Installed and accessible via `PATH` (`git --version`).
- **MySQL Server**: MySQL 8.0.16+ (tested on MySQL 8.0 / MySQL 8.4; MySQL 8.0.16+ enforces `CHECK` constraints).
- **MySQL Client**: Command-line client `mysql` in `PATH` (`mysql --version`). On Windows, the build script also automatically searches standard installation directories such as `C:\Program Files\MySQL\MySQL Server 8.0\bin` if not already on `PATH`.
- **Core Utilities**: `bash`, `mktemp`.

## Repository Information
- **GitHub Repository**: `Hunter-Yee/Warehouse-Returns-and-Refurbishment-Tracking-System`
- **Retrieval Mechanism**: The build script retrieves an isolated, exact copy using `git clone --quiet --no-checkout`, fetches the specific tag reference (`refs/tags/<TAG>`), checks it out detached into an isolated `.build-work/` directory, and verifies the resolved tag and commit SHA before proceeding.
- **Release Tag to Use**: `v2.1.0`

## Database Configuration
Configure the MySQL server connection prior to building. The script reads optional environment variables or local settings from `build/config.env` (copy from [`build/config.example.env`](build/config.example.env)):
- `DB_HOST`: Database server host (e.g., `127.0.0.1` or `localhost`).
- `DB_PORT`: Database port (default: `3306`).
- `DB_ADMIN_USER`: MySQL administrative account name with privileges to create databases, users, and grant roles (e.g., `root`).
- `DB_ADMIN_PASSWORD`: Administrator password.
- `TARGET_DB`: Name of the target schema to be created (must start with a letter, max 64 chars, containing letters, digits, and underscores, e.g., `warehouse_returns_test01`).

## Credentials and Security
- **No Committed Secrets**: `build/config.env` contains local administrative credentials and is strictly excluded via `.gitignore`.
- **Secure Password Handling**: The build script passes credentials to the MySQL client via the internal `MYSQL_PWD` environment variable rather than command-line flags, preventing exposure in process listings (`ps`).
- **Locked until a password is set**: the demo logins are created `ACCOUNT LOCK`ed and the build unlocks them only after setting `DEMO_PASSWORD`, failing if it cannot. There is no default password; set your own in `build/config.env` (the example's `change_me_locally` placeholder is rejected).
- **Routine owner**: every view, routine and trigger runs as `wr_owner@localhost`, a locked least-privileged account, not as the build account.
- **One build per server by default**: MySQL accounts and roles are server-wide. If `wr_*` accounts already serve another existing schema, the build stops instead of silently resetting their passwords and widening their access. Drop the old schema, use another server, or set `ALLOW_SHARED_ACCOUNTS=1` to share them deliberately.
- **Sample/Demonstration Accounts**: `database/03_security/010_roles.sql` defines 5 functional roles (`wr_role_receiving`, `wr_role_inspector`, `wr_role_technician`, `wr_role_manager`, `wr_role_admin`) and creates 6 sample login accounts matching `AppUser.LoginIdentifier` on `localhost` (`wr_receiving01`, `wr_inspector01`, `wr_technician01`, `wr_technician02`, `wr_manager01`, `wr_admin01`) with assigned default roles for testing and evaluation. Passwords are set during build via `DEMO_PASSWORD` in `build/config.env` rather than committed in source control.

## Build Command
Execute the build script from the repository root:

```bash
bash build/build_database.sh Hunter-Yee Warehouse-Returns-and-Refurbishment-Tracking-System v2.1.0 warehouse_returns_test01
```
or
```bash
& "C:\Program Files\Git\bin\bash.exe" build/build_database.sh Hunter-Yee Warehouse-Returns-and-Refurbishment-Tracking-System v2.1.0 warehouse_returns_demo01
```

### Argument Explanations
1. `OWNER`: GitHub username or organization (`Hunter-Yee`).
2. `REPO`: Repository name (`Warehouse-Returns-and-Refurbishment-Tracking-System`).
3. `TAG`: Exact Git release tag to build (`v2.1.0`).
4. `TARGET_DB`: Fresh target schema name (e.g., `warehouse_returns_test01`).

## Execution Order
The build executes SQL files strictly in the order listed in [`database/manifest.txt`](database/manifest.txt), guaranteeing all dependencies exist before dependents:
1. `00_create_database.sql`: Confirms database context.
2. `01_schema/010_tables.sql`: 15 base DDL tables with primary keys, composite keys, foreign keys, and `CHECK` constraints.
   - `01_schema/020_history_tables.sql`: 14 temporal history tables, one per core table (generated by `tools/generate_history_sql.py`).
   - `01_schema/030_schema_build.sql`: `SchemaBuild` / `SchemaBuildScript`, the in-database version stamp written by the build.
3. `02_programmability/000_routine_owner.sql`: Creates the locked routine owner `wr_owner`, then `02_programmability/010_views.sql`: reporting views (`vw_open_items`, `vw_item_recovery`, `vw_monthly_return_rate`, `vw_turnaround_by_outcome`).
4. `02_programmability/020_functions.sql`: Audit helper functions (acting login/user and shared transaction ID).
5. `02_programmability/030_procedures.sql`: Workflow stored procedures (`sp_record_initial_inspection`, `sp_approve_disposition`, `sp_assign_repair`, etc.).
6. `02_programmability/040_triggers.sql`: Movement and audit automation triggers (`trg_movement_before_insert`, `trg_movement_after_insert`).
   - `02_programmability/050_history_triggers.sql`: History capture triggers and append-only guards (generated).
   - `02_programmability/060_audit_trail.sql`: Audit trail grid views and the paged `sp_get_item_audit_trail` search procedure.
7. `03_security/010_roles.sql`: Role definitions and local test login accounts.
8. `03_security/020_grants.sql`: Principle-of-least-privilege RBAC object grants to roles.
9. `04_seed/010_reference_data.sql`: Core lookup codes (ItemStatus, Disposition, ConditionGrade, ClaimStatus, Locations).
10. `04_seed/020_sample_data.sql`: Realistic demonstration returns, products, vendors, and initial item states.
11. `05_validation/010_object_validation.sql`: Verifies counts of tables, views, constraints, indexes, procedures, and triggers.
12. `05_validation/020_data_validation.sql`: Verifies seed row counts and data integrity relationships.
13. `05_validation/030_smoke_tests.sql`: Runs non-destructive read-only smoke queries and sample FRD reporting queries (RQ-01–05).

## Database Recreation
- The build script implements **protected fresh builds**: it checks `information_schema.schemata` for the `TARGET_DB` name before creating it.
- If `TARGET_DB` already exists, the script deliberately **refuses to overwrite or delete it** and exits immediately with an error message.
- To rerun the build, **supply a new target database name** (e.g. `warehouse_returns_test02`). If an intentional replacement of an existing schema is required, drop it manually first in MySQL (`DROP DATABASE <TARGET_DB>;`) prior to rerunning the script.

## Initial / Sample Data
- Reference data seeds all 55 operational domain codes (including the 5 `Region` codes) and warehouse locations.
- Sample data populates realistic items across key operational scenarios: intake receiving, pending inspections, direct restocking paths, repairs, supplier vendor claims, and disposals.
- Initial validation verifies baseline item relationships (e.g. orphaned return lines, missing serial numbers on serial-tracked products).

## Verification Steps
After completion, the build script verifies that all 15 base tables exist:
- **Object Verification**: Confirms exactly 15 base tables, 2 views, foreign keys, indexes, 10 stored procedures, and 2 movement triggers via queries on `information_schema`.
- **Seed Record Counts**: Validates expected row counts (Users: 6, Roles: 5, ReferenceValues: 55, Vendors: 3, Products: 5, Locations: 7, Headers: 5, Items: 7, SalesSummary: 5).
- **Smoke Tests**: Executes test queries verifying view calculations (e.g. `vw_item_recovery`), status aggregations, and business report queries (RQ-01 through RQ-05). All query results are captured in the build log for inspection.

## Safety and Failure Handling
The build process enforces strict guardrails to prevent corrupted or partial installations:
- **Missing Prerequisites or Environment Variables**: Stops execution before modifying the database.
- **Failed Clone, Nonexistent Tag, or Version Mismatch**: Halts execution immediately if GitHub retrieval or checkout fails.
- **Inaccessible MySQL Server**: Verifies database connectivity upfront before attempting any modifications.
- **No Automatic Deletion**: An existing database is never deleted automatically; the script halts before making changes.
- **Sequential Fail-Fast SQL Pipeline**: Failed SQL scripts immediately stop all subsequent dependent scripts.
- **Object & Validation Failures**: Discrepancies in expected objects (e.g. fewer than 15 base tables) or validation tests cause the build to fail.
- **Logging**: All execution output, query results, and errors are cleanly separated and recorded in `.build-work/<REPO>-<TAG>-<ID>/build.log` and `error.log`.

## Reproducibility
- Builds are locked to an immutable release tag (`v2.1.0`) and verify the exact git commit SHA upon checkout.
- Order is deterministically driven by the repository's `database/manifest.txt`.
- Each build executes in an isolated temporary working directory with dedicated timestamped `build.log` and `error.log` files, ensuring complete traceability.

## Tests

After a fresh build, run both suites against the new schema (they use `build/config.env` and the demo role logins):

```bash
bash tests/acceptance_tests.sh warehouse_returns_test01   # FRD AC-01..AC-11 + security checks (needs a fresh build)
bash tests/audit_trail_tests.sh warehouse_returns_test01  # history tables and audit trail grid
```

The acceptance suite runs every acceptance criterion as the real role logins through the procedures, including a concurrent duplicate-serial race and the killed-transaction demo. The audit suite checks history capture, transaction grouping, the audit grid, paging, redaction, permission denials, append-only guards, rollback, audited admin changes, and rejected attempts. Each failed procedure call leaves one append-only `REJECTED` AuditLog row that survives the rollback; see [TDD §6.3](docs/warehouse_returns_technical_design.md). Output is saved to `tests/results/`; the latest committed run is 123 passed (1 skipped) and 66/66 on MySQL 8.4.11. Errors use the classes in [TDD §6.2](docs/warehouse_returns_technical_design.md).
