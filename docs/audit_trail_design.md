# Audit Trail Design: Temporal History Tables

This implements the final-project audit requirement: for the core business entity (a returned **unit**, `ReturnItem`), record who changed what and when, and provide a query a GUI screen can page through. Following the class design direction, the audit is a **history (temporal) table per core table** plus a **denormalized grid view**, not a single generic log.

## Objects

| Object | File | Purpose |
| --- | --- | --- |
| 14 `<Table>History` tables | `database/01_schema/020_history_tables.sql` | One per core table (all except `AuditLog`). Each mirrors its table's columns and keeps every version of every row. |
| 70 triggers | `database/02_programmability/050_history_triggers.sql` | Capture triggers (`AFTER INSERT/UPDATE/DELETE`) on each core table, and guard triggers (`BEFORE UPDATE/DELETE`) on each history table. |
| `fn_audit_login`, `fn_audit_user_id`, `fn_audit_transaction_id` | `database/02_programmability/020_functions.sql` | Who made the change, and which transaction it belonged to. |
| `vw_item_audit_trail` | `database/02_programmability/060_audit_trail.sql` | Grid view for the audit screen: one row per changed attribute, for a unit and everything recorded against it. |
| `vw_master_data_change_history` | same | The same grid for users, roles, role assignments, reference values, locations, products, vendors and monthly sales. |
| `sp_get_item_audit_trail` | same | Paged search used by the audit screen. |
| Generator | `tools/generate_history_sql.py` | Produces both history files from the live schema. Re-run it after changing a core table's columns. |
| `sp_internal_log_rejection` | `database/02_programmability/030_procedures.sql` | Writes the `REJECTED` AuditLog row for a failed call after its rollback (see [Rejected attempts](#rejected-attempts)). |
| Tests | `tests/audit_trail_tests.sh` | 66 checks run as the real role logins; saved output in `tests/results/`. |

## History table shape

Every history table has the base table's columns plus:

| Column | Meaning |
| --- | --- |
| `HistoryID` | Surrogate key for the version. |
| `ValidFrom` / `ValidTo` | Period during which this version was the current row (`ValidFrom` inclusive, `ValidTo` exclusive). The current version has `ValidTo = 9999-12-31 23:59:59.999999`. |
| `Operation` | `I` insert, `U` update, `D` delete. A `D` row holds the deleted values with `ValidFrom = ValidTo`. |
| `ChangedByLogin` | MySQL login of the session (`wr_manager01`, `root`, ...). `USER()` is the connecting client even inside `DEFINER` procedures. |
| `ChangedByUserID` | The `AppUser` for that login; `NULL` for setup accounts. |
| `TransactionID` | Shared by every row one database transaction wrote (see below). |

Indexes: `(primary key, ValidTo)` to find the open version and read one record's history; `(ValidFrom)` as the watermark for intraday incremental warehouse loads; `(TransactionID)`; and `(ReturnID, LineNumber, ValidFrom)` on history tables whose key does not start with the item key.

## How changes are captured

- **Insert:** write a version with `ValidFrom = now`, open-ended.
- **Update:** if any column changed, close the open version (`ValidTo = now`) and write the new one. An update that changes nothing writes nothing.
- **Delete:** close the open version and write a `D` version.

The triggers run inside the caller's transaction, so a rollback, a failed procedure, or a killed connection removes the history rows together with the business change. A failed procedure call is still recorded: see [Rejected attempts](#rejected-attempts) below. Because the triggers are on the tables, every write path is captured: procedures, the movement trigger's item update, administrator edits, and setup scripts.

**Append-only:** guard triggers reject any `DELETE` on a history table and any `UPDATE` other than closing the open version once. This applies to every account, including `root`. No application role is granted access to the history tables; they are read through the views and the procedure.

## Transaction IDs

`fn_audit_transaction_id()` returns `<connection id>-<transaction event id>` from `performance_schema.events_transactions_current`, which identifies the session's current transaction in real time. All history rows and all `AuditLog` rows written by one procedure call therefore share one ID. The procedures and the movement trigger now use it instead of a new `UUID()` per row, which fixes the midterm finding that `TransactionID` never grouped a transaction's rows. It also lets the grid show the business action (`DISPOSITION_APPROVED`, `ITEM_MOVED`, ...) that caused each data change.

The ID is unique for the life of the server process; pair it with the timestamps across restarts. (The `information_schema.INNODB_TRX` alternative was rejected because it is cached for about 0.1 s and returned the same ID for separate transactions in testing.)

## The grid view

`vw_item_audit_trail` combines `ReturnItemHistory`, `WorkOrderHistory`, `InspectionHistory`, `InventoryMovementHistory` and `VendorClaimHistory`. Each version becomes a JSON snapshot of display values (codes, names, amounts), is compared with the previous version of the same record using `LAG()`, and is unpivoted with `JSON_TABLE`:

| Column | Example |
| --- | --- |
| `EventAt` | `2026-11-27 18:18:48.43` |
| `ReturnID`, `LineNumber`, `ExternalReference` | `6`, `1`, `AUD-20261127181848` |
| `Entity`, `EntityKey` | `ReturnItem`, `Unit 6-1` · `VendorClaim`, `Claim 1` |
| `EventType` | `Created` / `Changed` / `Deleted` |
| `AttributeName`, `OldValue`, `NewValue` | `ItemStatus`, `ApprovedForRestock`, `Restocked` |
| `IsFinancial` | 1 for amounts (restock value, proceeds, costs, claim amounts) |
| `ChangedBy`, `ChangedByLogin` | `Morgan Lee`, `wr_receiving01` |
| `BusinessAction`, `TransactionID` | `ITEM_MOVED`, `183-5` |

Rows appear only for attributes that changed (all populated attributes for `Created`/`Deleted`).

## Audit screen query

```sql
CALL sp_get_item_audit_trail('RET-2026-1001', NULL, 1, 25);  -- reference, line (NULL = all), page, page size
```

- Result set 1: `TotalRows`, `Page`, `PageSize`, `TotalPages`, `IncludesFinancial`, for the grid's pager.
- Result set 2: that page of rows, oldest first. Each page is a separate `LIMIT`/`OFFSET` query, so the grid never loads the full history.
- Managers and Administrators may search (TDD §5: audit review). Amounts are returned only to Managers; Administrators get the redacted trail, which is the "redacted administrative view" the TDD promised. Operational roles use the non-financial operational views instead.
- Errors: unknown reference, page < 1, page size outside 1–200, inactive login.

Grants: `EXECUTE` on the procedure for Manager and Administrator; `SELECT` on `vw_item_audit_trail` for Manager only; `SELECT` on `vw_master_data_change_history` for Manager and Administrator.

## Audit trail query screen (final project GUI)

The **Audit Trail** tab of the app (`app/static/app.js`, `GET /api/audit/*` in `app/main.py`) is built on the objects above:

| Sub-tab | Endpoint → database object | What the user sees |
| --- | --- | --- |
| Timeline | `GET /api/audit/item?external_ref=…` → `sp_get_item_audit_trail` | One row per event that changed an important attribute of the unit or its related records: time, entity, attribute, old → new value, who (`ChangedBy`), business action, transaction. Paged 25 rows at a time |
| As-of snapshot | `GET /api/audit/snapshot?external_ref=…&as_of=…` → `sp_get_item_as_of_snapshot` | The unit and its related rows exactly as they were at a chosen time, rebuilt from the versions whose `[ValidFrom, ValidTo)` contains it |
| Master data | `GET /api/audit/master` → `sp_get_master_audit_trail` | Paged changes to products, vendors, locations, users, roles and reference values |

Every app request runs as `wr_app_service` on behalf of the acting user (`sp_set_app_context`), so history rows record both identities (`ChangedByLogin`, `ActingSystemLogin`) and the channel (`ChangeSource = UI`). Financial values are redacted for non-Managers. The 17 history tables also serve as the **warehouse watermark source** (`ValidFrom` index): see `warehouse/README.md`. Tests: AT 4–5, API-06, MT-07.

## Rejected attempts

History tables record only what was committed, so a rolled-back change leaves no version. Following Scorecard Principle 2 ("records rejected attempts too, in a way that survives the rollback"), every controlled write procedure's EXIT handler does four things:

1. It captures the error (`GET DIAGNOSTICS`).
2. It rolls the business change back.
3. It calls `sp_internal_log_rejection`, which writes one `AuditLog` row with `Action = 'REJECTED'` in its own committed transaction.
4. It re-raises the original error unchanged (`RESIGNAL`).

No new table is added. The row records:
- **who:** the staff member, the system login and the channel
- **what:** the target entity and key, the procedure, and the attempted parameters in `NewValues.Attempted`
- **why:** `SqlState`, `ErrorNumber` and `Message`

Rejected rows are append-only like all of AuditLog, and Managers can query them directly:

```sql
SELECT RecordedAt, UserID, ActingSystemLogin, ChangeSource, EntityName, RecordKey, NewValues
FROM AuditLog WHERE Action = 'REJECTED' ORDER BY AuditID DESC;
```

Example from `tests/audit_trail_tests.sh` section 9. Receiving tries a Manager approval through the application, and the call fails on purpose:

```
wr_receiving01 via wr_app_service (UI) | REJECTED ReturnItem {"ReturnID": 6, "LineNumber": 2} |
{"Message": "Active Manager login required", "SqlState": "45003", "Attempted": {"Amount": 999.00, "Outcome": "Restock"},
 "Procedure": "sp_approve_disposition", "ErrorNumber": 50003}
```

The unit's status and history are unchanged; only the rejection row remains. Not logged:
- an attempt with no identifiable staff member, such as the setup account or `wr_app_service` without context, because `AuditLog.UserID` is required
- a call MySQL refuses before the procedure starts (`ERROR 1370`)

Details are in TDD section 6.3.

## Measured results (MySQL 8.4.11)

From `tests/results/` and a scaled run with `database/06_performance/`:

- 66 of 66 audit checks pass, covering the workflow as each role, history capture, transaction grouping, the grid, paging and redaction, permission denials, append-only guards, rollback, audited admin changes, and rejected attempts that survive the rollback.
- One unit's trail with 100,006 units loaded: **0.17 ms**. MySQL pushes the `ReturnID` filter through the view's `UNION ALL`, CTEs and window function, so only that return's history is read.
- Write cost: loading 100,000 units took 9.1 s with the history triggers versus 5.3 s without, since each row now also writes a version.

## Midterm findings addressed

| Finding | Now |
| --- | --- |
| Audit log can be edited | History tables are append-only for every account (the `AuditLog` guards remain). |
| Administration bypasses audit | Every admin table has a history table; changes appear in `vw_master_data_change_history` with old/new values and the administrator's name. |
| Movement audit rows under-record status and completion | `ReturnItemHistory` records the full row, so the final move shows `ItemStatus` → `Restocked` and `CompletionAt` explicitly. |
| `TransactionID` never groups a transaction | One ID per database transaction, shared by history and `AuditLog`. |
| TDD's redacted administrator view did not exist | `sp_get_item_audit_trail` redacts amounts for non-Managers. |
| Evidence stops at loading | `tests/audit_trail_tests.sh` runs the workflow and saves its output. |
| Failed attempts leave no evidence (Principle 2) | Each failed procedure call leaves one append-only `REJECTED` AuditLog row, written after the rollback. |

## Maintenance

After adding or changing columns on a core table, rebuild a scratch schema and regenerate:

```bash
MYSQL_PWD=... python3 tools/generate_history_sql.py --host 127.0.0.1 --port 3306 --user root --schema <scratch_db>
```

If the new column matters to the audit screen, also add it to that entity's `JSON_OBJECT` snapshot in `060_audit_trail.sql`.
