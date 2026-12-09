# Warehouse Returns and Refurbishment Tracking System

Traceability Matrix, final project
Rajdeep Villuri and Hunter Yee | December 2026

Each functional requirement in [FRD 3.0](warehouse_returns_frd_simplified_v2_1.md) maps to the objects that implement it and to the test cases that verify it. Test IDs:
- **AC-nn**: FRD acceptance criteria. AC-01 … AC-11 run in `tests/acceptance_tests.sh`.
- **AT n**: sections of `tests/audit_trail_tests.sh`.
- **MD n**: sections of `tests/metadata_and_context_tests.sh`.
- **API-nn**: `tests/app_api_tests.py`.
- **WH-nn**: `tests/warehouse_tests.py`.
- **MT-nn**: manual GUI tests in the [Testing Plan](warehouse_returns_testing_plan.md) §7.

Results are in `tests/results/`.

## Midterm requirements (ODS)

| FR | Requirement | Implementation | Verified by |
| --- | --- | --- | --- |
| FR-01 | Products | `Product` (unique SKU, vendor, `SerialRequired`); Manager grants; `ProductHistory` | AC-01, AC-08 |
| FR-02 | Intake | `sp_register_return_with_region` (`sp_register_return`, `sp_register_single_return` delegate to it); Product row lock + locking open-serial read (defect D-2); trimmed unique reference | AC-01 (incl. concurrent race, direct-INSERT denial), API-05 |
| FR-03 | Inspections | `Inspection`; `sp_record_initial_inspection`, `sp_record_postrepair_inspection`, `sp_record_final_inspection` | AC-02, AC-04, API-06 |
| FR-04 | Approval | `sp_approve_disposition`, `sp_withdraw_approval` | AC-02, AC-04, MD 4 |
| FR-05 | Repair orders | `WorkOrder`; `sp_assign_repair`, `sp_start_repair`, `sp_complete_repair`, `sp_cancel_work_order` | AC-03 |
| FR-06 | Restock eligibility | Restock checks in `sp_approve_disposition` | AC-04 |
| FR-07 | Movements | `sp_move_item`; `trg_movement_before_insert`, `trg_movement_after_insert` | AC-05 |
| FR-08 | Vendor claims | `VendorClaim`; `sp_submit_claim`, `sp_approve_claim`, `sp_settle_claim`, `sp_deny_claim`, `sp_cancel_claim` | AC-06 |
| FR-09 | Search, financial restriction | `vw_open_items`; column-level `ReturnItem` grants; Manager-only financial views | AC-07, API-02 (redacted tiles), MT-08 |
| FR-10 | Reports RQ-01 … RQ-05, monthly sales | `vw_open_items`, `sp_get_item_audit_trail`, `vw_monthly_return_rate`, `vw_item_recovery`, `vw_turnaround_by_outcome`; `sp_enter_monthly_sales` | AC-07, AC-08, AC-09 |
| FR-11 | Permissions and audit | Grants (TDD §5); `AuditLog`; 17 history tables + capture triggers; append-only guards; `fn_audit_transaction_id`; rejected attempts as `REJECTED` AuditLog rows via `sp_internal_log_rejection` | AC-10, AT 2–7, AT 9 |
| FR-12 | Recovery values | Value columns on `ReturnItem` / `WorkOrder` / `VendorClaim`; `vw_item_recovery` | AC-09, WH-02 |
| FR-13 | Inspection types and links | Composite FK `Inspection → WorkOrder`; latest-order checks | AC-02, AC-04 |
| FR-14 | Authenticated actor, technician scope | Actor resolution in every procedure (`fn_audit_login`); assigned-technician checks | AC-03, MD 3 |
| FR-15 | Administration | Admin grants; guard triggers; `vw_master_data_change_history` | AC-10, AC-11, AT 8, API-06 (master history) |

## Final project, Part 1: operational application

| FR | Requirement | Implementation | Verified by |
| --- | --- | --- | --- |
| FR-16 | Daily operational dashboard | `sp_get_operational_dashboard`; `GET /api/dashboard`; Dashboard tab (`app/static/app.js`) | MD 5, API-02, API-07, MT-01, MT-08 |
| FR-17 | Drill-down from metrics | KPI card → filtered `GET /api/items/open`; `GET /api/items/{id}/{line}`; `sp_get_open_items_page` filters (status, location, overdue, search) | MD 5, API-03, MT-02, MT-03 |
| FR-18 | Paged grid loading | `sp_get_open_items_page` (page, page size 1–200, total count); `IntersectionObserver` scroll paging, 25 rows per request | MD 5, API-03, MT-02 |
| FR-19 | Metadata-driven screens and validations | `WorkflowTransition`, `WorkflowActionField`, `ReferenceValue`; `sp_get_workflow_metadata`, `sp_get_indicator_metadata`; `sp_internal_validate_transition`; workflow guard triggers; GUI form builder | MD 1, MD 2, MD 4, API-04, MT-04, MT-05, MT-06 |
| FR-20 | Audit trail query screen | `<Table>History` tables; `vw_item_audit_trail`; `sp_get_item_audit_trail` (paged, redacted); `sp_get_item_as_of_snapshot`; `sp_get_master_audit_trail`; Audit Trail tab | AT 4, AT 5, API-06, MT-07 |
| FR-21 | Two identities | `wr_app_service`; `sp_set_app_context` / `sp_clear_app_context`; `fn_audit_login`, `fn_audit_system_login`, `fn_audit_source`; history columns `ActingSystemLogin`, `ChangeSource` | MD 3, API-01, API-05 |
| FR-22 | Region capture | `ReturnHeader.RegionID` → `ReferenceValue` (domain `Region`); `sp_register_return_with_region`; `WorkflowActionField` row `region`; GUI header field | WH-09, API-04, API-05, MT-04 |

## Final project, Part 2: data warehouse and reporting

| FR | Requirement | Implementation | Verified by |
| --- | --- | --- | --- |
| FR-23 | Columnar warehouse, read-only extract | DuckDB `warehouse.duckdb`, schema `dw` (`warehouse/sql/dw_schema.sql`): `fact_return_item`, `fact_sales_monthly`, `dim_*`; `wr_etl` / `wr_role_etl` SELECT-only grants | WH-01, WH-02, WH-07, WH-08 |
| FR-24 | Intraday incremental watermark loads | `warehouse/etl.py sweep` / `schedule`: `ValidFrom` watermark on `<Table>History` with lookback, consistent snapshot, upsert by key, one DuckDB transaction; `etl_watermark`, `etl_batch` | WH-03, WH-04, WH-05, WH-10 |
| FR-25 | Reporting DB and Power BI simulation | `reporting.duckdb`, schema `rpt` (`warehouse/sql/reporting_build.sql`); `warehouse/sql/powerbi_queries.sql` PB-01 … PB-10; `warehouse/report.py` | WH-02, WH-06 |
| FR-26 | Demo volume | `database/07_demo_data/010_load_demo_volume.sql`; `warehouse/simulate_activity.py` | AC-20 evidence (loader output), volume runs of WH and API suites |

## Reports to tests

| Report | Source | Verified by |
| --- | --- | --- |
| RQ-01 … RQ-05 | ODS views/procedures | AC-07, AC-08, AC-09, `05_validation/030_smoke_tests.sql` |
| PB-01 Quarterly revenue and profit by region | `rpt.quarterly_region_financials` | WH-02 (equals ODS by region × quarter), WH-06 |
| PB-02 … PB-10 | `rpt.*` marts | WH-06 (all queries run; marts total to warehouse; freshness) |

## Coverage check

Every FR-01 … FR-26 has at least one automated test. FR-16 … FR-20 also have manual GUI tests (MT-01 … MT-08) for what only a person can judge: layout, smooth scrolling, and generated forms.
