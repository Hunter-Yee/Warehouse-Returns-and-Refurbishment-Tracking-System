-- Final-project demo volume (NOT in database/manifest.txt).
-- Run AFTER a normal build, as the database setup account:
--   mysql ... --database=<TARGET_DB> < database/07_demo_data/010_load_demo_volume.sql
-- Baseline validation (020_data_validation.sql) expects the 7 seed items, so run this only
-- after the build has validated.
--
-- Purpose: enough ODS volume that the dashboard, paged drill-down grid, filtering and the
-- warehouse's quarterly revenue/profit by region reporting are visibly meaningful.
-- Default: 6,000 return headers (~12,000 units) received from 2025-01-01 through today,
-- across the 5 Region codes, 8 quarters (2025-Q1 .. 2026-Q4), with:
--   * completed units (Restocked / Liquidated / Disposed) carrying their money columns,
--   * a repair path (WorkOrder with labor and parts cost) for ~22% of units,
--   * vendor claims for ~12% of units (Settled / Approved / Submitted / Denied),
--   * an initial Inspection row for every unit past AwaitingInspection,
--   * open work in every workflow state, weighted to recent receipts, including returns
--     received TODAY (dashboard "received today" / "completed today" tiles),
--   * 24 months of SalesSummary per product (return-rate reporting).
-- Override volume before running:  SET @demo_returns = 2000;
--
-- Everything is synthetic and tagged: ExternalReference 'DEMO-nnnnnn', serials
-- 'DEMO-SN-...'. Rows are inserted directly by the setup account (like the performance
-- loader): the goal is realistic VOLUME, not a workflow test. The history (temporal)
-- triggers still fire, so every row gets its history version and the warehouse
-- watermark sees it.
-- Pseudo-random but deterministic: values derive from CRC32 of the row key, so two loads
-- of the same size produce the same business data.
-- Safe to repeat: if any DEMO- header exists, nothing is inserted.

SET @demo_returns = COALESCE(@demo_returns, 6000);
SET @demo_loaded = (SELECT COUNT(*) > 0 FROM ReturnHeader WHERE ExternalReference LIKE 'DEMO-%');
SET @demo_start = DATE('2025-01-01');
SET @demo_now = UTC_TIMESTAMP(6);
SET @demo_today = UTC_DATE();
SET @demo_span = DATEDIFF(@demo_today, @demo_start);
SELECT @demo_returns AS RequestedReturns, @demo_start AS FirstDay, @demo_today AS LastDay,
       IF(@demo_loaded, 'Already loaded: no rows will be inserted', 'Loading') AS LoaderAction;

SET @u_recv  = (SELECT UserID FROM AppUser WHERE LoginIdentifier = 'wr_receiving01');
SET @u_insp  = (SELECT UserID FROM AppUser WHERE LoginIdentifier = 'wr_inspector01');
SET @u_tech1 = (SELECT UserID FROM AppUser WHERE LoginIdentifier = 'wr_technician01');
SET @u_tech2 = (SELECT UserID FROM AppUser WHERE LoginIdentifier = 'wr_technician02');
SET @u_mgr   = (SELECT UserID FROM AppUser WHERE LoginIdentifier = 'wr_manager01');

DROP TEMPORARY TABLE IF EXISTS tmp_demo_seq;
DROP TEMPORARY TABLE IF EXISTS tmp_demo_hdr;
DROP TEMPORARY TABLE IF EXISTS tmp_demo_unit;
DROP TEMPORARY TABLE IF EXISTS tmp_demo_product;
DROP TEMPORARY TABLE IF EXISTS tmp_demo_region;

CREATE TEMPORARY TABLE tmp_demo_seq (n INT UNSIGNED PRIMARY KEY) ENGINE=InnoDB;
INSERT INTO tmp_demo_seq (n)
WITH d AS (SELECT 0 AS v UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4
           UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9)
SELECT a.v + 10*b.v + 100*c.v + 1000*e.v + 10000*f.v
FROM d a CROSS JOIN d b CROSS JOIN d c CROSS JOIN d e CROSS JOIN d f;

-- List price per product drives the recovery money (restock ~55-85%, liquidation ~12-35%).
CREATE TEMPORARY TABLE tmp_demo_product ENGINE=InnoDB AS
SELECT ROW_NUMBER() OVER (ORDER BY ProductID) - 1 AS k, ProductID, SKU, SerialRequired, VendorID,
       CASE SKU WHEN 'LAP-100' THEN 649.00 WHEN 'MON-200' THEN 189.00 WHEN 'TOA-300' THEN 39.00
                WHEN 'CHA-400' THEN 229.00 WHEN 'KBD-500' THEN 29.00 ELSE 99.00 END AS ListPrice
FROM Product WHERE IsActive = 1;
SET @n_products = (SELECT COUNT(*) FROM tmp_demo_product);

-- Region weights (share of volume) and a margin factor so regions differ in the reports.
CREATE TEMPORARY TABLE tmp_demo_region (
 lo SMALLINT, hi SMALLINT, Code VARCHAR(32), Margin DECIMAL(4,2), PRIMARY KEY (lo)
) ENGINE=InnoDB;
INSERT INTO tmp_demo_region VALUES
 (0,   279, 'Northeast', 1.05),
 (280, 469, 'West',      1.10),
 (470, 649, 'Midwest',   0.95),
 (650, 839, 'Southeast', 0.90),
 (840, 999, 'Southwest', 1.00);

-- One row per header: received time and region. day offset is skewed toward recent dates
-- (business growth); the last 1% of headers land TODAY, before the current time.
CREATE TEMPORARY TABLE tmp_demo_hdr ENGINE=InnoDB AS
SELECT s.n,
       CONCAT('DEMO-', LPAD(s.n, 6, '0')) AS ExternalReference,
       CASE WHEN s.n >= @demo_returns - GREATEST(FLOOR(@demo_returns / 100), 5)
            THEN GREATEST(TIMESTAMP(@demo_today),
                          @demo_now - INTERVAL (1 + CRC32(CONCAT('t', s.n)) MOD 480) MINUTE)
            ELSE TIMESTAMP(@demo_start)
                 + INTERVAL FLOOR(@demo_span * POW((s.n + 0.5) / @demo_returns, 0.8)) DAY
                 + INTERVAL (7 * 60 + CRC32(CONCAT('m', s.n)) MOD 660) MINUTE
       END AS ReceivedAt,
       CRC32(CONCAT('r', s.n)) MOD 1000 AS RegionRoll
FROM tmp_demo_seq s
WHERE s.n < @demo_returns AND @demo_loaded = 0;

START TRANSACTION;

INSERT INTO ReturnHeader (ExternalReference, ReceivedAt, ReceivingUserID, RegionID)
SELECT h.ExternalReference, LEAST(h.ReceivedAt, @demo_now), @u_recv, rv.ReferenceValueID
FROM tmp_demo_hdr h
JOIN tmp_demo_region rg ON h.RegionRoll BETWEEN rg.lo AND rg.hi
JOIN ReferenceValue rv ON rv.Domain = 'Region' AND rv.Code = rg.Code
ORDER BY h.n;

-- One row per unit with its whole simulated lifecycle decided up front.
-- AgeDays drives the state: recent units are open, older units are mostly complete.
-- Path: Restock / Liquidate / Dispose, or RepairRestock (repair, then restock).
CREATE TEMPORARY TABLE tmp_demo_unit ENGINE=InnoDB AS
SELECT x.*,
       CASE WHEN x.Roll2 < 400 THEN 'Restock' WHEN x.Roll2 < 620 THEN 'RepairRestock'
            WHEN x.Roll2 < 880 THEN 'Liquidate' ELSE 'Dispose' END AS Path
FROM (
 SELECT rh.ReturnID, l.ln AS LineNumber, rh.ReceivedAt, rh.RegionID, rg.Margin,
        h.n * 4 + l.ln AS i,
        DATEDIFF(@demo_today, DATE(rh.ReceivedAt)) AS AgeDays,
        CRC32(CONCAT('a', h.n, '-', l.ln)) MOD 1000 AS Roll1,
        CRC32(CONCAT('b', h.n, '-', l.ln)) MOD 1000 AS Roll2,
        CRC32(CONCAT('c', h.n, '-', l.ln)) MOD 1000 AS Roll3,
        CRC32(CONCAT('d', h.n, '-', l.ln)) MOD 1000 AS Roll4
 FROM tmp_demo_hdr h
 JOIN ReturnHeader rh ON rh.ExternalReference = h.ExternalReference
 JOIN tmp_demo_region rg ON h.RegionRoll BETWEEN rg.lo AND rg.hi
 -- 1-3 lines; Q4 (holiday season) receipts get one extra line.
 JOIN (SELECT 1 AS ln UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4) l
   ON l.ln <= 1 + CRC32(CONCAT('l', h.n)) MOD 3 + IF(MONTH(rh.ReceivedAt) IN (11, 12), 1, 0)
) x;

ALTER TABLE tmp_demo_unit
 ADD COLUMN ProductK INT, ADD COLUMN Done TINYINT, ADD COLUMN OpenState VARCHAR(32),
 ADD COLUMN CompletionAt DATETIME(6), ADD COLUMN ApprovedAt DATETIME(6);

UPDATE tmp_demo_unit SET ProductK = (Roll3 * 7 + LineNumber) MOD @n_products;

-- Completion: 3-20 days after receipt. Units that would complete in the future stay open,
-- and ~6% of older units are still open (overdue work for the dashboard).
UPDATE tmp_demo_unit
SET CompletionAt = ReceivedAt + INTERVAL (3 + Roll4 MOD 18) DAY + INTERVAL (Roll1 MOD 480) MINUTE;
UPDATE tmp_demo_unit
SET Done = IF(CompletionAt <= @demo_now AND NOT (Roll3 < 60 AND AgeDays <= 60), 1, 0);
UPDATE tmp_demo_unit SET CompletionAt = NULL WHERE Done = 0;

-- Open units: where are they in the workflow? Depends on age and path.
UPDATE tmp_demo_unit
SET OpenState = CASE
  WHEN Done = 1 THEN NULL
  WHEN AgeDays <= 1 THEN 'AwaitingInspection'
  WHEN AgeDays <= 4 THEN IF(Roll1 < 450, 'AwaitingInspection', 'AwaitingDecision')
  WHEN Path = 'RepairRestock' THEN ELT(1 + Roll1 MOD 3, 'ApprovedForRepair', 'InRepair', 'AwaitingFinalInspection')
  WHEN Path = 'Restock'   THEN IF(Roll1 < 300, 'AwaitingDecision', 'ApprovedForRestock')
  WHEN Path = 'Liquidate' THEN IF(Roll1 < 300, 'AwaitingDecision', 'ApprovedForLiquidation')
  ELSE IF(Roll1 < 300, 'AwaitingDecision', 'ApprovedForDisposal') END;
UPDATE tmp_demo_unit
SET ApprovedAt = CASE WHEN Done = 1 OR OpenState LIKE 'Approved%' OR OpenState IN ('InRepair', 'AwaitingFinalInspection')
                      THEN LEAST(ReceivedAt + INTERVAL (1 + Roll2 MOD 2) DAY, COALESCE(CompletionAt, @demo_now))
                      ELSE NULL END;

INSERT INTO ReturnItem
 (ReturnID, LineNumber, ProductID, SerialNumber, ReturnReasonID, ItemStatusID, CurrentLocationID,
  ApprovedOutcomeID, ApprovedByUserID, ApprovedAt, CompletionAt,
  RestockEstimatedValue, LiquidationProceeds, DisposalCost)
SELECT u.ReturnID, u.LineNumber, p.ProductID,
       IF(p.SerialRequired = 1, CONCAT('DEMO-SN-', u.ReturnID, '-', u.LineNumber), NULL),
       rr.ReferenceValueID, st.ReferenceValueID, loc.LocationID,
       oc.ReferenceValueID, IF(oc.ReferenceValueID IS NULL, NULL, @u_mgr), u.ApprovedAt, u.CompletionAt,
       -- Money is recorded at approval (procedure behaviour): estimated value / proceeds / cost.
       IF(u.ApprovedAt IS NOT NULL AND u.Path IN ('Restock', 'RepairRestock')
          AND (u.Done = 1 OR u.OpenState = 'ApprovedForRestock'),
          ROUND(p.ListPrice * u.Margin * (0.55 + (u.Roll4 MOD 300) / 1000), 2), NULL),
       IF(u.ApprovedAt IS NOT NULL AND u.Path = 'Liquidate',
          ROUND(p.ListPrice * u.Margin * (0.12 + (u.Roll4 MOD 230) / 1000), 2), NULL),
       IF(u.ApprovedAt IS NOT NULL AND u.Path = 'Dispose',
          ROUND(4 + (u.Roll4 MOD 22) + p.ListPrice * 0.02, 2), NULL)
FROM tmp_demo_unit u
JOIN tmp_demo_product p ON p.k = u.ProductK
JOIN ReferenceValue rr ON rr.Domain = 'ReturnReason'
 AND rr.Code = ELT(1 + u.Roll3 MOD 5, 'Defective', 'Damaged', 'Unwanted', 'WrongItem', IF(u.Roll1 < 500, 'Defective', 'Other'))
JOIN ReferenceValue st ON st.Domain = 'ItemStatus'
 AND st.Code = COALESCE(u.OpenState, CASE u.Path WHEN 'Liquidate' THEN 'Liquidated' WHEN 'Dispose' THEN 'Disposed' ELSE 'Restocked' END)
JOIN Location loc ON loc.LocationCode = CASE
  WHEN u.Done = 1 THEN CASE u.Path WHEN 'Liquidate' THEN 'LIQ-01' WHEN 'Dispose' THEN 'DIS-01' ELSE 'SALE-01' END
  WHEN u.OpenState = 'AwaitingInspection' THEN 'INT-01'
  WHEN u.OpenState IN ('AwaitingDecision', 'AwaitingFinalInspection') THEN 'INSP-01'
  WHEN u.OpenState IN ('ApprovedForRepair', 'InRepair') THEN 'REP-01'
  ELSE 'STO-01' END
LEFT JOIN ReferenceValue oc ON oc.Domain = 'Disposition' AND u.ApprovedAt IS NOT NULL
 AND oc.Code = CASE u.Path WHEN 'RepairRestock' THEN IF(u.Done = 1, 'Restock', 'Repair') ELSE u.Path END
ORDER BY u.ReturnID, u.LineNumber;

-- Initial inspection for every unit that has left AwaitingInspection.
INSERT INTO Inspection (ReturnID, LineNumber, InspectorUserID, InspectedAt, InspectionTypeID,
                        ConditionGradeID, InspectionResultID, Notes, WorkOrderNumber)
SELECT u.ReturnID, u.LineNumber, @u_insp,
       LEAST(u.ReceivedAt + INTERVAL (2 + u.Roll1 MOD 20) HOUR, COALESCE(u.ApprovedAt, @demo_now)),
       it.ReferenceValueID, cg.ReferenceValueID, ir.ReferenceValueID, 'Synthetic demo inspection', NULL
FROM tmp_demo_unit u
JOIN ReferenceValue it ON it.Domain = 'InspectionType' AND it.Code = 'Initial'
JOIN ReferenceValue cg ON cg.Domain = 'ConditionGrade'
 AND cg.Code = CASE u.Path WHEN 'Restock' THEN IF(u.Roll2 < 200, 'A', 'B') WHEN 'RepairRestock' THEN 'C'
                           WHEN 'Liquidate' THEN IF(u.Roll2 < 750, 'B', 'C') ELSE 'D' END
JOIN ReferenceValue ir ON ir.Domain = 'InspectionResult'
 AND ir.Code = IF(u.Path = 'Restock', 'Pass', 'Fail')
WHERE COALESCE(u.OpenState, '') <> 'AwaitingInspection';

-- Repair path: one work order. Completed (with cost) for finished / post-repair units,
-- InProgress for InRepair, Open for ApprovedForRepair.
INSERT INTO WorkOrder (ReturnID, LineNumber, WorkOrderNumber, AssignedTechnicianUserID, WorkOrderStatusID,
                       CreatedAt, StartedAt, CompletedAt, WorkDetails, TotalLaborCost, TotalPartsCost)
SELECT u.ReturnID, u.LineNumber, 1, IF(u.Roll1 MOD 2 = 0, @u_tech1, @u_tech2), ws.ReferenceValueID,
       u.ApprovedAt,
       IF(u.Done = 1 OR u.OpenState IN ('InRepair', 'AwaitingFinalInspection'), u.ApprovedAt + INTERVAL 4 HOUR, NULL),
       IF(u.Done = 1 OR u.OpenState = 'AwaitingFinalInspection', u.ApprovedAt + INTERVAL 1 DAY, NULL),
       'Synthetic demo repair',
       IF(u.Done = 1 OR u.OpenState IN ('InRepair', 'AwaitingFinalInspection'), ROUND(p.ListPrice * 0.06 + 18 + u.Roll3 MOD 60, 2), 0),
       IF(u.Done = 1 OR u.OpenState IN ('InRepair', 'AwaitingFinalInspection'), ROUND(p.ListPrice * 0.08 + u.Roll2 MOD 45, 2), 0)
FROM tmp_demo_unit u
JOIN tmp_demo_product p ON p.k = u.ProductK
JOIN ReferenceValue ws ON ws.Domain = 'WorkOrderStatus'
 AND ws.Code = CASE WHEN u.Done = 1 OR u.OpenState = 'AwaitingFinalInspection' THEN 'Completed'
                    WHEN u.OpenState = 'InRepair' THEN 'InProgress' ELSE 'Open' END
WHERE u.Path = 'RepairRestock' AND u.ApprovedAt IS NOT NULL;

-- Vendor claims on ~12% of approved units. Older claims are settled (cash in), some denied;
-- recent ones are still Submitted / Approved.
INSERT INTO VendorClaim (ReturnID, LineNumber, VendorID, RequestedAmount, ClaimStatusID, SubmittedAt,
                         SettlementAmount, SettledAt, RecordedByUserID, ClaimReference)
SELECT c.ReturnID, c.LineNumber, c.VendorID, c.Requested, cs.ReferenceValueID, c.SubmittedAt,
       IF(c.StatusCode = 'Settled', ROUND(c.Requested * (0.60 + (c.Roll4 MOD 400) / 1000), 2), NULL),
       IF(c.StatusCode = 'Settled', LEAST(c.SubmittedAt + INTERVAL (10 + c.Roll1 MOD 25) DAY, @demo_now), NULL),
       @u_mgr, CONCAT('VC-DEMO-', c.ReturnID, '-', c.LineNumber)
FROM (
 SELECT u.*, p.VendorID, ROUND(p.ListPrice * 0.35 + 5, 2) AS Requested,
        u.ApprovedAt + INTERVAL 1 DAY AS SubmittedAt,
        CASE WHEN DATEDIFF(@demo_today, DATE(u.ApprovedAt)) > 40
             THEN IF(u.Roll1 < 850, 'Settled', 'Denied')
             ELSE IF(u.Roll1 < 500, 'Submitted', 'Approved') END AS StatusCode
 FROM tmp_demo_unit u
 JOIN tmp_demo_product p ON p.k = u.ProductK
 WHERE u.ApprovedAt IS NOT NULL AND u.Roll2 MOD 100 < 12
   AND u.ApprovedAt + INTERVAL 1 DAY <= @demo_now
) c
JOIN ReferenceValue cs ON cs.Domain = 'ClaimStatus' AND cs.Code = c.StatusCode;

-- 24 months of sales per product (return-rate denominator); keeps any existing month row.
INSERT IGNORE INTO SalesSummary (ProductID, CalendarMonth, UnitsSold, SourceReference, EnteredByUserID, UpdatedAt)
SELECT p.ProductID, m.CalendarMonth,
       -- Sized for realistic return rates (~4-15% of units sold).
       ROUND(CASE p.SKU WHEN 'LAP-100' THEN 1500 WHEN 'MON-200' THEN 1350 WHEN 'TOA-300' THEN 900
                        WHEN 'CHA-400' THEN 700 ELSE 2600 END
             * (1 + (m.k / 40)) * IF(MONTH(m.CalendarMonth) IN (11, 12), 1.45, 1)
             * (0.9 + (CRC32(CONCAT(p.SKU, m.k)) MOD 200) / 1000)),
       CONCAT('DEMO-SALES-', DATE_FORMAT(m.CalendarMonth, '%Y-%m')), @u_mgr,
       m.CalendarMonth + INTERVAL 1 MONTH + INTERVAL 2 DAY
FROM tmp_demo_product p
JOIN (SELECT s.n AS k, @demo_start + INTERVAL s.n MONTH AS CalendarMonth
      FROM tmp_demo_seq s WHERE s.n < 24) m
  ON m.CalendarMonth < DATE_FORMAT(@demo_today, '%Y-%m-01')
WHERE @demo_loaded = 0;

COMMIT;

DROP TEMPORARY TABLE tmp_demo_unit;
DROP TEMPORARY TABLE tmp_demo_hdr;
DROP TEMPORARY TABLE tmp_demo_region;
DROP TEMPORARY TABLE tmp_demo_product;
DROP TEMPORARY TABLE tmp_demo_seq;

ANALYZE TABLE ReturnHeader, ReturnItem, Inspection, WorkOrder, VendorClaim, SalesSummary;

-- Evidence: what was loaded.
SELECT COUNT(*) AS DemoReturns, MIN(ReceivedAt) AS FirstReceived, MAX(ReceivedAt) AS LastReceived
FROM ReturnHeader WHERE ExternalReference LIKE 'DEMO-%';
SELECT s.Code AS ItemStatus, COUNT(*) AS Units
FROM ReturnItem ri JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
WHERE rh.ExternalReference LIKE 'DEMO-%' GROUP BY s.Code ORDER BY Units DESC;
SELECT r.Code AS Region, COUNT(DISTINCT rh.ReturnID) AS Returns, COUNT(*) AS Units
FROM ReturnHeader rh JOIN ReturnItem ri ON ri.ReturnID = rh.ReturnID
JOIN ReferenceValue r ON r.ReferenceValueID = rh.RegionID
WHERE rh.ExternalReference LIKE 'DEMO-%' GROUP BY r.Code ORDER BY r.Code;
SELECT (SELECT COUNT(*) FROM WorkOrder) AS WorkOrders, (SELECT COUNT(*) FROM VendorClaim) AS VendorClaims,
       (SELECT COUNT(*) FROM Inspection) AS Inspections, (SELECT COUNT(*) FROM SalesSummary) AS SalesMonths;
