# Warehouse Returns and Refurbishment Tracking System

Functional Requirements Document

Rajdeep Villuri and Hunter Yee
Database Systems Implementations
December 2026  |  Version 3.0  |  Final project scope (adds sections 3.1, 4.2, 7.1, 8.1 and AC-12 to AC-20 to the midterm version 2.1)

## 1 Purpose and scope

Our project tracks each returned product unit from warehouse intake through inspection, repair when needed, and final restocking, liquidation, or disposal. Staff need to know what was returned, its condition, its location, and the next approved action. Managers need reports on open items, return rates, turnaround time, and recovered value.

This version defines a 15-table database covering products and vendors, returned units, inspections, repair orders, movements, claims, monthly sales totals, users and roles, and audit history. One shared ReferenceValue table supports reasons, grades, statuses, and other controlled lists. Administrators maintain reference labels and active flags while preserving history and established workflow rules.

The midterm focused on the ERD, MySQL schema, sample records, basic data operations, SQL reports, authorization, auditing, and transaction rollback. The final project builds on that database (the operational data store, ODS) in two parts:

1. **Operational application:** ODS → application service → GUI. It has a daily operational dashboard, drill-down grids that load one page at a time, screens and validations generated from workflow and INDICATOR/VALUE metadata, and an audit trail query screen.
2. **Data warehouse and reporting:** a columnar warehouse loaded from the ODS several times a day, which feeds a reporting database that Power BI would read. Queries simulate the Power BI pull, for example quarterly revenue and profit by region.

The ODS grows to 18 tables: three metadata tables are added, and `Return` gains a region. Customer refunds, payment processing, shipping integration, a production website, repair-parts inventory, partial claim payments, reopening, and advanced corrections are outside scope.

## 2 Users and responsibilities

| Role | Responsibilities |
| --- | --- |
| Receiving staff | Register returns and units; record permitted item movements; search operational records. |
| Inspector | Record condition grades and Initial, PostRepair, or Final inspection results. |
| Technician | Start and complete assigned repair orders; enter work performed and total labor and parts costs. |
| Manager | Maintain products and vendors; approve dispositions; assign repairs; manage claims and sales summaries; review all reports. |
| Administrator | Maintain accounts, roles, locations, and active reference values; preserve history. Business approvals and financial reporting require Manager access. |

A user may hold several of the five defined roles through UserRole. Vendors are records, not system users. Operational roles may search normal return information; claim amounts and the recovery report are restricted to Managers.

## 3 Functional requirements

High priority supports workflow or required controls; Medium supports retrieval and reporting. FR-01 through FR-15 retain their identifiers. FR-13 includes all three inspection types; FR-15 includes reference administration through one shared table.

| ID | Priority | Required behavior |
| --- | --- | --- |
| FR-01 | High | The system shall maintain products with a unique SKU, description, primary vendor, and serial-number requirement. |
| FR-02 | High | The system shall register a return with a unique external reference, receipt time, and receiving user, and create a separate line for each physical unit, its product, reason, required serial number, and intake location. |
| FR-03 | High | The system shall record each inspection with its item, inspector, time, condition grade, result, and notes, while preserving earlier inspection records. |
| FR-04 | High | The system shall allow only a Manager to approve Repair, Restock, Liquidate, or Dispose after the latest applicable inspection is conclusive, recording the approving user and time. |
| FR-05 | High | The system shall create a repair order only after Repair approval and record its assigned Technician, status, work details, completion time, and total labor and parts costs. |
| FR-06 | High | The system shall allow restocking only with Manager approval, grade A or B, and a passing latest applicable inspection. After repair, the check must identify the most recently completed order. |
| FR-07 | High | The system shall record item movements and atomically update current location, any resulting terminal status, completion time, and audit history. |
| FR-08 | High | The system shall allow a Manager to record at most one lifetime vendor claim per item, its requested amount and status, and one settlement received not exceeding the requested amount. It shall record payments, not process them. |
| FR-09 | Medium | The system shall search operational records by return ID, SKU, serial number, status, or location, and apply role restrictions to financial details. |
| FR-10 | Medium | The system shall provide RQ-01 through RQ-05 and allow a Manager to enter one monthly sales summary per product and calendar month. |
| FR-11 | High | The system shall enforce role permissions and append audit entries identifying the user, time, record, action, and old/new values for protected changes. |
| FR-12 | High | The system shall store restock estimated value, liquidation proceeds, disposal cost, repair labor/parts totals, and vendor settlement amounts, and calculate net recovery from them. |
| FR-13 | High | The system shall classify inspections as Initial, PostRepair, or Final, with Pass, Fail, or Inconclusive results. PostRepair and repaired-item Final checks shall reference the latest completed order for the same item. |
| FR-14 | High | The system shall identify the authenticated business user and allow a Technician to update only their assigned InProgress order, or start their assigned Open order. |
| FR-15 | High | The system shall allow an Administrator to maintain accounts, role assignments, locations, and active reference values for reasons, grades, statuses, and roles while preserving referenced history and workflow controls. |

### 3 1 Final project requirements

| ID | Priority | Required behavior |
| --- | --- | --- |
| FR-16 | High | The application shall show a dashboard of daily operational metrics: open units by workflow state, units received today, units completed today, open units older than seven days, open work orders and open claims. Managers additionally see today's completed net recovery and the open pipeline's estimated recovery. |
| FR-17 | High | Selecting a dashboard metric shall open a grid of the underlying units filtered to that metric (drill-down). Selecting a row shall open that unit's detail and history. The grid shall also filter by status, location, overdue and free-text search (reference, SKU, serial). |
| FR-18 | High | Grids shall load only one page of rows at a time (default 25), with the total row count, and request the next page as the user scrolls or pages. A grid shall never load a whole table. |
| FR-19 | High | Screens, form fields, drop-down options, action buttons and validation rules (required, minimum value, maximum length, default, help text) shall be generated from workflow metadata (`WorkflowTransition`, `WorkflowActionField`) and INDICATOR/VALUE metadata (`ReferenceValue`), not hard-coded per screen. The database shall enforce the same transitions and roles. |
| FR-20 | High | An audit trail query screen shall let a user search a returned unit by return ID or external reference and see every version of the unit and its related records (who made the change, what changed, when) from the history tables. It shall support an as-of snapshot and master-data change history, and redact financial values for non-Managers. |
| FR-21 | High | The application service shall connect with its own system identity and record the acting human user on every change (two identities). A caller cannot act as another user, and nothing can be written without an acting user. |
| FR-22 | High | Intake shall record the sales region a return came from, chosen from active `Region` values; an unknown or inactive region is rejected. |
| FR-23 | High | The system shall extract the ODS into a warehouse in columnar storage, as a star schema: a returned-unit fact, a monthly sales fact, and region, date, product, vendor and code dimensions. It shall use a read-only extract account. |
| FR-24 | High | The warehouse shall be loaded intraday by incremental watermark sweeps, not one end-of-day batch. Each sweep extracts only units changed since the previous watermark, is safe to repeat, leaves the watermark unchanged if it fails, and is logged. |
| FR-25 | High | The warehouse shall feed a separate reporting database of aggregated marts, refreshed after each sweep. Reporting queries shall simulate the Power BI pull, including quarterly revenue and profit by region (section 7.1). |
| FR-26 | Medium | The ODS shall be populable with enough fictional data (thousands of units across several quarters and all regions) for paging, filtering, drill-down and aggregation to be visibly meaningful. |

Initial inspection supports intake, PostRepair checks completed work, and Final records an optional additional check before disposition. A passing PostRepair or Final check can qualify a repaired item; both types are not required for the same repair. Section 5 defines their permitted states.

## 4 Data requirements

This 15-table model lists primary keys (PK), foreign keys (FK), and stored facts. Composite keys use every listed column. Controlled lists reference ReferenceValue IDs; SQL types and indexes appear in the ERD and technical design.

| Table | Primary key | Information to store |
| --- | --- | --- |
| Vendor | VendorID | Name, contact name, email, phone, active flag. |
| Product | ProductID | Unique SKU, description, VendorID FK, serial-required flag, active flag. |
| Return | ReturnID | Unique external reference, ReceivedAt, ReceivingUserID FK. |
| ReturnItem | ReturnID + LineNumber | ReturnID FK, ProductID FK, serial, reason/status/outcome FKs, CurrentLocationID FK, ApprovedByUserID FK, ApprovedAt, CompletionAt, restock estimate, liquidation proceeds, disposal cost. |
| Inspection | InspectionID | ReturnID + LineNumber FK, InspectorUserID FK, time, type/grade/result FKs, notes, optional WorkOrderNumber; composite FK with the item key. |
| WorkOrder | ReturnID + LineNumber + WorkOrderNumber | ReturnID + LineNumber FK, AssignedTechnicianUserID FK, status FK, created/started/completed times, work details, total labor cost, total parts cost. |
| InventoryMovement | MovementID | ReturnID + LineNumber FK, SourceLocationID and DestinationLocationID FKs, time, MovedByUserID FK, movement-type FK, notes. |
| Location | LocationID | Unique code, name, location-type FK, active flag. |
| VendorClaim | ClaimID | Unique ReturnID + LineNumber FK, VendorID FK, requested amount, status FK, submitted/settled times, settlement amount, RecordedByUserID FK, claim reference. |
| SalesSummary | ProductID + CalendarMonth | ProductID FK, whole units sold, source reference, EnteredByUserID FK, update time. |
| User | UserID | Unique login identifier, display name, active flag. |
| Role | RoleID | Unique role code, description, active flag; permissions remain controlled. |
| UserRole | UserID + RoleID | Both key columns are FKs; each row assigns one role to one user. |
| AuditLog | AuditID | UserID FK, time, action, entity, record key, old/new values, transaction identifier. |
| ReferenceValue | ReferenceValueID | Domain, code, description, active flag; unique Domain + Code. One table for all controlled lists; Role and Location stay separate. |

Each ReturnItem is one physical unit; three identical units require three lines, with no quantity field. Initial CurrentLocationID is retained in audit history. A Technician is a User with that role. WorkOrderNumber is local to its item; the full key includes ReturnID and LineNumber.

Status identifies the workflow step; approved outcome is the Manager-selected path. Repair is intermediate. CompletionAt is set when Restocked, Liquidated, or Disposed commits. There is no separate Closed status or generic recovery amount.

ReferenceValue domains are ReturnReason, ConditionGrade, ItemStatus, WorkOrderStatus, ClaimStatus, InspectionType, InspectionResult, Disposition, LocationType, MovementType and (final project) Region. Each FK targets ReferenceValueID; controlled writes require the correct domain and active flag.

### 4 2 Final project data

| Table / change | Primary key | Information to store |
| --- | --- | --- |
| Return (changed) | ReturnID | Adds optional RegionID FK to ReferenceValue (domain Region). |
| WorkflowTransition | TransitionID | Entity, action code and label, from status (NULL = creation), to status, required role, procedure name, display order, active flag. Unique entity + action + from + to. |
| WorkflowActionField | ActionFieldID | Entity, action code, field name and label, field type, indicator domain for drop-downs, filter code, default value, required flag, minimum value, maximum length, display order, help text, active flag. |
| RoleEntitlement | EntitlementID | Role FK, asset type (TABLE/VIEW/PROCEDURE/FUNCTION), asset name, privileges, column scope, active flag. |

Each core table also has a `<Table>History` table with every version of each row (ValidFrom/ValidTo, operation, changed-by login and user, acting system login, change source, transaction ID). The warehouse and reporting schemas are listed in ERD tab 05 and the TDD.

### 4 1 Relationships for the ERD

| Relationship | Type | Participation and meaning |
| --- | --- | --- |
| Return to ReturnItem | 1:N | Each committed Return has at least one item; each item requires one Return. ReturnItem is weak, with partial key LineNumber and identifying owner ReturnID. |
| Vendor to Product | 1:N | A Vendor may supply many Products or none; each Product requires one primary Vendor. |
| Product to ReturnItem | 1:N | A Product may appear in many returned units or none; each item requires one Product. |
| ReturnItem to events | 1:N | An item may have many inspections, work orders, and movements or none. Each event requires one item. |
| ReturnItem to VendorClaim | 1:1 | The claim is optional for the item. Each claim requires exactly one item; the item key is unique in VendorClaim. |
| User to Role | M:N | Users may have several roles and roles several users, resolved by UserRole. Each acting user requires an active account and at least one role assignment. |
| Other references | 1:N | Locations, users, vendors, and ReferenceValue rows may be referenced by many records. Product has monthly SalesSummary records; WorkOrder has PostRepair/Final checks. Initial checks have no order. |

N:1 reads a 1:N relationship in reverse, such as Inspection to ReturnItem. The ERD must mark total/partial participation, show all attributes and proposed types, and include key, derived, composite, and multivalued examples. Net recovery is derived; vendor contact is composite; user roles are multivalued conceptually and stored through UserRole.

## 5 Business rules and validation

**BR-01  **SKUs, external return references, location codes, and login identifiers are unique. Item/event references must identify existing parent records.

**BR-02  **A committed Return has at least one line. ReturnItem uses ReturnID plus a positive LineNumber as its key. All item events reference both components.

**BR-03  **Serial-required products need a nonblank serial number. The same product/normalized-serial pair cannot have two open items, including concurrent intake attempts.

**BR-04  **Grades are A like new, B usable with wear, C needs repair, and D beyond repair. Restock requires A/B and a passing latest applicable inspection.

**BR-05  **Only a Manager approves outcomes. Repaired restock requires new approval and the latest passing PostRepair or Final check, dated at/after completion of the latest order for the same item. Later Fail/Inconclusive blocks restock.

**BR-06  **Amounts cannot be negative; a submitted claim request and a received settlement must be positive, and a settlement cannot exceed the requested claim amount. Sold quantities are nonnegative integers. Calculated net recovery may be negative.

**BR-07  **Each item has at most one active order, meaning Open or InProgress. An order requires Repair approval; only its assigned active Technician may start or complete it.

**BR-08  **A movement starts at the current location and ends at a different valid active location. Movement, item update, and audit entry commit together or all roll back.

**BR-09  **An item has zero or one lifetime claim, created before item closure. Its existing claim may settle later without changing item completion, status, or location.

**BR-10  **Only listed transitions are allowed. Completed items/orders cannot reopen or change. Referenced history is not deleted; accounts, locations, roles, and reference values are deactivated. New uses require active values in the correct domain.

### 5 1 Reference administration

Administrators may add reasons and edit reference descriptions/active flags; Role and Location have their own maintenance. Referenced rows cannot be deleted, recoded, or moved to another domain. Inactive values remain readable in history but cannot be selected for new records. Values needed by open work or enabled transitions cannot be deactivated. Grade meanings, workflow codes, and role permissions change only through a controlled design update; editing a label never changes business behavior.

Seed reasons: Damaged, Defective, WrongItem, Unwanted, Other. Location types: Intake, Inspection, Repair, Storage, SaleableStock, LiquidationExit, DisposalExit. Movement types: Relocate, Restock, Liquidate, Dispose. Grades, statuses, inspection types/results, and dispositions use their established values.

### 5 2 Item workflow

| Current item status | Event and allowed next status |
| --- | --- |
| AwaitingInspection | Initial Pass/Fail -> AwaitingDecision. Inconclusive leaves the item awaiting another Initial inspection. |
| AwaitingDecision | Manager approval -> ApprovedForRepair, ApprovedForRestock, ApprovedForLiquidation, or ApprovedForDisposal. Restock eligibility must pass BR-04/05. |
| ApprovedForRepair | Assigned Technician starts its Open order -> InRepair. Manager may cancel an unstarted order/approval -> AwaitingDecision. |
| InRepair | Assigned Technician completes the order, including unsuccessful repair work and costs -> AwaitingFinalInspection. |
| AwaitingFinalInspection | PostRepair or Final Pass/Fail -> AwaitingDecision. Inconclusive requires another linked check. |
| ApprovedForRestock | Final move into SaleableStock -> Restocked. |
| ApprovedForLiquidation | Final dispatch through LiquidationExit -> Liquidated. |
| ApprovedForDisposal | Final disposal through DisposalExit -> Disposed. |
| Restocked Liquidated Disposed | Terminal; CompletionAt is required. No new item movement, repair order, or reopening is allowed. |

WorkOrder transitions are Open -> InProgress -> Completed, or Open -> Cancelled by a Manager. Started work is completed even if unsuccessful, then inspected. Claim transitions are Submitted -> Approved, Denied, or Cancelled; Approved -> Settled or Cancelled. Settled, Denied, and Cancelled are terminal. Only Settled has a received amount and receipt time.

A Manager may withdraw an unstarted approval to AwaitingDecision, cancelling any Open order and clearing outcome, approver, time, and pending value; AuditLog preserves history. Initial checks require AwaitingInspection and no order. PostRepair requires AwaitingFinalInspection. Final is allowed in AwaitingFinalInspection or AwaitingDecision; it requires the latest completed order if repaired, otherwise no order. In AwaitingDecision, Final leaves the state unchanged; a new conclusive result is needed after Inconclusive.

## 6 Main transaction flows

UC-01 Receive and inspect: Receiving staff validate products, serials, reasons, and locations and commit the return and unit lines together. An Inspector records an Initial result; a conclusive result permits Manager decision. Invalid intake rolls back. Links: FR-01 to FR-04, FR-13.

UC-02 Repair: A Manager approves Repair and assigns an order. Its Technician records work/costs and completes it. A linked PostRepair or Final check returns the item to decision; Fail permits another repair or disposition. Links: FR-05, FR-06, FR-13, FR-14.

UC-03 Complete disposition: A Manager approves the final path and records its required amount, including known zero. Receiving staff confirm movement. Location, eligibility, terminal status, completion, and audit are validated and committed together. Routine moves preserve status. Links: FR-04, FR-06, FR-07, FR-12.

UC-04 Claim and review: A Manager records claims/settlement, sales, and reports. Users search items; Administrators maintain accounts, roles, locations, and reference values. Links: FR-08 to FR-12, FR-15.

## 7 Reports and queries

| ID and report | Required output |
| --- | --- |
| RQ-01 Open returns | Item key, SKU, status, location, receipt time, and elapsed days open. Filter by status/location; include only items without CompletionAt and sort oldest first. |
| RQ-02 Item history | For one item, list inspections, repairs, movements, approvals, and completion in event-time order with staff names. Claim amounts and financial details require Manager access. |
| RQ-03 Monthly return rate | For each product/month: received units, sold units, and received / sold x 100, rounded to two decimals. Count ReturnItem rows by receipt month. Missing or zero sales -> N/A; zero returns with positive sales -> 0%. |
| RQ-04 Recovery value | For items completed in a chosen period: final outcome, restock estimate, liquidation proceeds, vendor settlement, labor cost, parts cost, disposal cost, and net recovery, with totals by outcome. Manager only. |
| RQ-05 Turnaround and delays | Count completed items and average elapsed days from receipt to completion by final outcome. Separately list open items older than seven elapsed days, oldest first; exclude open items from completion averages. |

### 7 1 Warehouse reports (simulated Power BI pull)

These run against the reporting database, never the ODS. Revenue and profit use the RQ-04 rules and are recognised in the quarter the unit was completed: revenue = restock estimate + liquidation proceeds + settled vendor cash; cost = repair labor + parts + disposal; profit = revenue − cost.

| ID | Report |
| --- | --- |
| PB-01 | Quarterly revenue, cost, profit and margin by region |
| PB-02 | Profit matrix: region × quarter |
| PB-03 | Company quarterly trend with quarter-over-quarter and year-over-year growth |
| PB-04 | Current-quarter region ranking against the same quarter last year |
| PB-05 | Annual revenue and profit by region |
| PB-06 | Outcome mix by region, current quarter |
| PB-07 | Monthly return rate by product, last six months |
| PB-08 | Vendor claim recovery by vendor |
| PB-09 | Open pipeline by region and status |
| PB-10 | Data freshness: which intraday load and ODS watermark the numbers reflect |

Monthly return rate compares same-month activity, not a sales cohort. SalesSummary is unique by product/month, with CalendarMonth represented by the first day of the month. Date filters include the start and exclude the end; reporting uses one documented warehouse time zone.

Net recovery equals restock estimated value plus liquidation proceeds plus received vendor settlement, minus all repair labor, repair parts, and disposal cost. Store the inputs and calculate the total. Show estimates separately from cash; unpaid claims contribute zero. Only the value matching the approved disposition is populated. Aggregate work orders per item before joining other events to prevent duplicate totals. A later settlement changes the report when rerun for that completed item.

## 8 Security and audit history

User, Role, and UserRole represent business identities and entitlements. A trusted login or controlled demonstration session establishes the acting UserID; a caller cannot gain permission by supplying another user ID. Controlled procedures or transactions check active account, role, workflow state, and Technician assignment. Limited MySQL accounts or grants demonstrate broad access separation without unrestricted writes to protected tables.

Technicians update only their assigned active work and labor/parts totals. Managers control approvals, assignments, claims, disposition values, sales entry, and financial reports. Administrators maintain accounts, roles, locations, and reference values; permission changes remain controlled. Active work requires reassignment before account deactivation; occupied locations and required roles remain active.

AuditLog records protected inserts and changes to status, location, approval, costs, claims, accounts, assignments, roles, and reference values, with actor, time, key, action, old/new values, and transaction identifier. A trigger or trusted process appends entries in the same transaction. Ordinary roles cannot directly write or delete audit rows. Manager and Administrator may inspect authorized views; financial values require Manager access.

AuditLog also records rejected attempts. When a controlled operation fails, it is rolled back and then one `REJECTED` entry is appended in a separate committed transaction. The entry holds the actor, time, target record, procedure, attempted values and error, so failed attempts survive the rollback.

For the course trigger demonstration, an authorized movement insert updates CurrentLocationID through one designated trigger. The controlled transaction validates and locks the item and commits the movement, status/completion changes, and audit history together. A forced error or killed transaction rolls back every uncommitted effect, including audit entries for those changes.

### 8 1 Final project security

The application service uses one system account (`wr_app_service`) and binds the acting staff login for each request. Procedures resolve that login to an active AppUser and role exactly as for a direct login. Every history row records both the human (`ChangedByLogin`) and the system (`ActingSystemLogin`, `ChangeSource`). The warehouse extract uses its own read-only account (`wr_etl`): SELECT on base and history tables, with no EXECUTE and no writes.

## 9 Assumptions and constraints

The system covers one warehouse, one physical unit per line, one primary vendor per product, and USD amounts with decimal cents. A serialized unit may return again as a new item only after its earlier item closes. Sales totals and all demonstration records are fictional and entered manually.

Costs are total labor and total parts per order. A completed repair or disposition is not edited or reopened; staff verify amounts before completion. There are no partial claim settlements or general correction procedures. A valid saleable restock uses the latest passing inspection; earlier checks remain historical.

The project uses MySQL and a 15-table model designed for third normal form. One shared ReferenceValue table replaces ten separate lookup tables. Role supports UserRole membership; Location supports physical movement history. Foreign keys and controlled writes enforce category, active-value, and workflow rules. SQL types, indexes, authentication, integration, performance targets, and normalization evidence belong in the technical design.

## 10 Acceptance criteria

These are planned implementation tests. Use cases for direct restock, successful and failed repair, liquidation, disposal, settlement, and delayed open items. Collect successful SQL results and rejected operations; the tests are not claims of completed implementation.

| Test | Requirement links | Expected demonstration |
| --- | --- | --- |
| AC-01 | FR-01 FR-02 | Create three units of one SKU as three lines. Reject duplicate SKU/reference, unknown product, missing required serial, and a second concurrent open product/serial pair. |
| AC-02 | FR-03 FR-04 FR-13 | Record all three inspection types. Initial has no order; repaired PostRepair/Final links to the same item's latest completed order. Reject a wrong-item link and approval after Inconclusive or by Receiving staff. |
| AC-03 | FR-05 FR-14 | Reject an order without Repair approval, a second active order, negative cost, and another Technician's update. Complete assigned work with $10 labor and $5 parts. |
| AC-04 | FR-06 FR-13 | Allow direct restock after Initial/Final Pass with A/B and approval. After repair, allow PostRepair or Final Pass for the latest order. Reject older-order or pre-completion checks; a later Fail/Inconclusive blocks restock. |
| AC-05 | FR-07 FR-11 | Confirm routine relocation preserves status. Reject a stale source or inactive destination. Force an error and kill an uncommitted movement; verify movement, location, status, completion, and audit all roll back. |
| AC-06 | FR-08 | Reject a second lifetime claim and a new claim on a closed item. Settle an existing approved claim after completion without changing item status/location/completion. |
| AC-07 | FR-09 FR-10 / RQ-01 RQ-02 | Search by every required key/filter; show item history and oldest open items. Restrict claim and financial details to Managers. |
| AC-08 | FR-10 / RQ-03 RQ-05 | Show 10 returned / 200 sold = 5%; missing/zero sales = N/A. Completion in two and four days averages three days; an eight-day open item is delayed and excluded from that average. |
| AC-09 | FR-10 FR-12 / RQ-04 | Show $60 restock estimate + $5 settlement - $15 repair cost = $50 net. Show $30 liquidation - $8 repair = $22; disposal $4 plus repair $6 gives -$10. Multiple events do not multiply totals. |
| AC-10 | FR-11 FR-15 | Maintain accounts, locations, and role assignments. Reject direct audit writes and terminal-item reopening. Verify actor/time/old-new capture and the location-update trigger. |
| AC-11 | FR-11 FR-15 | Administrator adds a reason and edits a grade/status label. Deactivate a reason used only by completed items: history still resolves it; new use fails. Reject referenced deletion/recoding, wrong-domain values, and deactivation needed by open work. Confirm reference edits are audited. |

Midterm evidence will include the ERD, schema and sample-data build scripts, 3NF explanation, role grants and access tests, JOIN/subquery/GROUP BY reports, constraint failures, trigger output, audit capture, and rollback results. Store the FRD in repository Markdown and diagrams as editable .drawio sources with SVG exports and an explanation.

### Final project acceptance criteria

| Test | Requirement links | Expected demonstration |
| --- | --- | --- |
| AC-12 | FR-16 FR-17 FR-18 | Dashboard counts match the ODS. Clicking a metric opens the matching filtered grid. The grid returns 25 rows per page with a total count, loads the next page on scroll, and rejects page size 0 or above 200. |
| AC-13 | FR-19 | Intake and workflow screens show exactly the fields, options and buttons in the metadata for the acting role. Deactivating a transition removes its button and the database rejects the action. A new reason appears in the drop-down without code change. |
| AC-14 | FR-20 FR-11 | Search a unit by ID or reference. Every change appears with who, what and when. The as-of snapshot reproduces the earlier state. Non-Managers see financial values redacted. History cannot be altered. |
| AC-15 | FR-21 | Changes made through the app record the human login and `wr_app_service`. With no acting user, or with a spoofed one, the change is rejected. |
| AC-16 | FR-22 | Intake with a valid region stores it. An unknown region is rejected. Legacy intake without a region still works and reports as Unassigned. |
| AC-17 | FR-23 FR-26 | Initial load: warehouse unit and sales rows equal the ODS. Revenue, cost and profit by region × quarter equal the ODS `vw_item_recovery`. Columns are stored in compressed column segments. The extract account cannot write or execute. |
| AC-18 | FR-24 | After ODS activity, the next sweep extracts exactly the changed units and nothing else. A sweep with no changes extracts 0. Re-reading an overlapping window creates no duplicates. A failed sweep keeps the watermark, and the next sweep recovers the change. |
| AC-19 | FR-25 | Reporting marts total exactly to the warehouse. All ten PB queries run. PB-10 names the latest batch and watermark. After an intraday sweep, PB-01/PB-04 reflect the new activity. |
| AC-20 | FR-26 | The demo loader produces about 6,000 returns / 13,000 units over 8 quarters and 5 regions, with units in every workflow state, including today. |

The test procedures and results are in the [Testing Plan](warehouse_returns_testing_plan.md); the requirement → implementation → test mapping is in the [Traceability Matrix](traceability_matrix.md).

