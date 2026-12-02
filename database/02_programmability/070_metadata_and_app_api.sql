-- Warehouse Returns: metadata-driven GUI & paged operational API procedures (MySQL 8.0.16+).
-- Powers the App Service and dynamic UI screens (Final Req Part 1, Principles 3A, 4, 11).
-- Run after 060_audit_trail.sql.
DELIMITER $$

-- ---------------------------------------------------------------------------
-- 1. Indicator / Value metadata (Principle 11): combo boxes and code validation.
DROP PROCEDURE IF EXISTS sp_get_indicator_metadata$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_get_indicator_metadata(
 IN p_domain VARCHAR(32)
)
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;

 SELECT u.UserID INTO v_actor
 FROM AppUser u
 JOIN UserRole ur ON ur.UserID = u.UserID
 JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
 WHERE u.LoginIdentifier = fn_audit_login() AND u.IsActive = 1
 LIMIT 1;
 IF v_actor IS NULL THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO = 50003, MESSAGE_TEXT = 'Active staff login with an active role required';
 END IF;

 SELECT rv.ReferenceValueID, rv.Domain, rv.Code, rv.Description, rv.DisplayOrder
 FROM ReferenceValue rv
 WHERE rv.IsActive = 1
   AND (p_domain IS NULL OR TRIM(p_domain) = '' OR rv.Domain = TRIM(p_domain))
 ORDER BY rv.Domain, rv.DisplayOrder, rv.Code;
END$$

-- ---------------------------------------------------------------------------
-- 2. Workflow metadata & dynamic form fields (Principle 4 & Final Req Part 1).
-- Result set 1: transitions enabled for the acting user's active roles.
-- Result set 2: field definitions and validation rules for those transitions.
DROP PROCEDURE IF EXISTS sp_get_workflow_metadata$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_get_workflow_metadata(
 IN p_entity VARCHAR(32),
 IN p_from_status_code VARCHAR(32)
)
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_entity VARCHAR(32);
 DECLARE v_from_code VARCHAR(32);

 SELECT u.UserID INTO v_actor
 FROM AppUser u
 JOIN UserRole ur ON ur.UserID = u.UserID
 JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
 WHERE u.LoginIdentifier = fn_audit_login() AND u.IsActive = 1
 LIMIT 1;
 IF v_actor IS NULL THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO = 50003, MESSAGE_TEXT = 'Active staff login with an active role required';
 END IF;

 SET v_entity = NULLIF(TRIM(p_entity), '');
 SET v_from_code = NULLIF(TRIM(p_from_status_code), '');

 SELECT wt.TransitionID, wt.EntityName, wt.ActionCode, wt.ActionLabel,
        fs.Code AS FromStatusCode, ts.Code AS ToStatusCode,
        r.RoleCode AS RequiredRoleCode, wt.ProcedureName, wt.DisplayOrder
 FROM WorkflowTransition wt
 LEFT JOIN ReferenceValue fs ON fs.ReferenceValueID = wt.FromStatusID
 JOIN ReferenceValue ts ON ts.ReferenceValueID = wt.ToStatusID
 JOIN Role r ON r.RoleID = wt.RequiredRoleID AND r.IsActive = 1
 JOIN UserRole ur ON ur.RoleID = r.RoleID AND ur.UserID = v_actor
 WHERE wt.IsActive = 1
   AND (v_entity IS NULL OR wt.EntityName = v_entity)
   AND (v_from_code IS NULL OR fs.Code = v_from_code)
 ORDER BY wt.EntityName, wt.DisplayOrder, wt.TransitionID;

 SELECT DISTINCT af.ActionFieldID, af.EntityName, af.ActionCode, af.FieldName, af.FieldLabel,
        af.FieldType, af.IndicatorDomain, af.FilterCode, af.DefaultValue,
        af.IsRequired, af.MinValue, af.MaxLength, af.DisplayOrder, af.HelpText
 FROM WorkflowActionField af
 JOIN WorkflowTransition wt
   ON wt.EntityName = af.EntityName AND wt.ActionCode = af.ActionCode AND wt.IsActive = 1
 LEFT JOIN ReferenceValue fs ON fs.ReferenceValueID = wt.FromStatusID
 JOIN Role r ON r.RoleID = wt.RequiredRoleID AND r.IsActive = 1
 JOIN UserRole ur ON ur.RoleID = r.RoleID AND ur.UserID = v_actor
 WHERE af.IsActive = 1
   AND (v_entity IS NULL OR wt.EntityName = v_entity)
   AND (v_from_code IS NULL OR fs.Code = v_from_code)
 ORDER BY af.EntityName, af.ActionCode, af.DisplayOrder, af.ActionFieldID;
END$$

-- ---------------------------------------------------------------------------
-- 3. Daily operational dashboard KPIs (Final Req Part 1).
-- Financial totals are returned ONLY when the acting user holds the Manager role.
DROP PROCEDURE IF EXISTS sp_get_operational_dashboard$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_get_operational_dashboard()
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_is_manager TINYINT(1) DEFAULT 0;
 DECLARE v_today_start DATETIME(6);

 SELECT u.UserID, MAX(r.RoleCode = 'Manager') INTO v_actor, v_is_manager
 FROM AppUser u
 JOIN UserRole ur ON ur.UserID = u.UserID
 JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
 WHERE u.LoginIdentifier = fn_audit_login() AND u.IsActive = 1
 GROUP BY u.UserID;
 IF v_actor IS NULL THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO = 50003, MESSAGE_TEXT = 'Active staff login with an active role required';
 END IF;

 SET v_today_start = TIMESTAMP(UTC_DATE(), '00:00:00.000000');

 SELECT
  (SELECT COUNT(*) FROM ReturnItem WHERE CompletionAt IS NULL) AS TotalOpenItems,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
   WHERE ri.CompletionAt IS NULL AND s.Code = 'AwaitingInspection') AS AwaitingInspectionCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
   WHERE ri.CompletionAt IS NULL AND s.Code = 'AwaitingDecision') AS AwaitingDecisionCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
   WHERE ri.CompletionAt IS NULL AND s.Code IN ('ApprovedForRepair','InRepair')) AS InRepairCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
   WHERE ri.CompletionAt IS NULL AND s.Code = 'AwaitingFinalInspection') AS AwaitingFinalInspectionCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
   WHERE ri.CompletionAt IS NULL AND s.Code IN ('ApprovedForRestock','ApprovedForLiquidation','ApprovedForDisposal')) AS ApprovedExitCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
   WHERE ri.CompletionAt IS NULL AND rh.ReceivedAt < UTC_TIMESTAMP(6) - INTERVAL 7 DAY) AS OverdueOpenCount,
  (SELECT COUNT(*) FROM ReturnItem ri JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
   WHERE rh.ReceivedAt >= v_today_start) AS ReceivedTodayCount,
  (SELECT COUNT(*) FROM ReturnItem WHERE CompletionAt >= v_today_start) AS CompletedTodayCount,
  (SELECT COUNT(*) FROM WorkOrder wo JOIN ReferenceValue s ON s.ReferenceValueID = wo.WorkOrderStatusID
   WHERE s.Code IN ('Open','InProgress')) AS OpenWorkOrdersCount,
  (SELECT COUNT(*) FROM VendorClaim vc JOIN ReferenceValue s ON s.ReferenceValueID = vc.ClaimStatusID
   WHERE s.Code IN ('Submitted','Approved')) AS OpenClaimsCount,
  v_is_manager AS IncludesFinancial,
  CASE WHEN v_is_manager = 1 THEN
   (SELECT COALESCE(SUM(NetRecovery), 0.00) FROM vw_item_recovery WHERE CompletionAt >= v_today_start)
   ELSE NULL END AS CompletedTodayNetRecovery,
  CASE WHEN v_is_manager = 1 THEN
   (SELECT COALESCE(SUM(NetRecovery), 0.00) FROM vw_item_recovery WHERE CompletionAt IS NULL)
   ELSE NULL END AS OpenPipelineEstRecovery;
END$$

-- ---------------------------------------------------------------------------
-- 4. Paged operational drill-down grid over open items (Final Req Part 1).
-- Never loads the full table: enforces page >= 1 and page_size between 1 and 200.
DROP PROCEDURE IF EXISTS sp_get_open_items_page$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_get_open_items_page(
 IN p_status_code VARCHAR(32),
 IN p_location_code VARCHAR(40),
 IN p_search VARCHAR(100),
 IN p_overdue_only TINYINT(1),
 IN p_page INT UNSIGNED,
 IN p_page_size INT UNSIGNED
)
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_status VARCHAR(32);
 DECLARE v_location VARCHAR(40);
 DECLARE v_search VARCHAR(100);
 DECLARE v_overdue TINYINT(1);
 DECLARE v_total INT UNSIGNED DEFAULT 0;
 DECLARE v_offset INT UNSIGNED DEFAULT 0;

 SELECT u.UserID INTO v_actor
 FROM AppUser u
 JOIN UserRole ur ON ur.UserID = u.UserID
 JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
 WHERE u.LoginIdentifier = fn_audit_login() AND u.IsActive = 1
 LIMIT 1;
 IF v_actor IS NULL THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO = 50003, MESSAGE_TEXT = 'Active staff login with an active role required';
 END IF;

 IF p_page IS NULL OR p_page < 1 THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO = 50001, MESSAGE_TEXT = 'Page must be 1 or greater';
 END IF;
 IF p_page_size IS NULL OR p_page_size < 1 OR p_page_size > 200 THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO = 50001, MESSAGE_TEXT = 'Page size must be between 1 and 200';
 END IF;

 SET v_status = NULLIF(TRIM(p_status_code), '');
 SET v_location = NULLIF(TRIM(p_location_code), '');
 SET v_search = NULLIF(TRIM(p_search), '');
 SET v_overdue = COALESCE(p_overdue_only, 0);

 SELECT COUNT(*) INTO v_total
 FROM vw_open_items o
 WHERE (v_status IS NULL OR o.ItemStatus = v_status)
   AND (v_location IS NULL OR o.LocationCode = v_location)
   AND (v_overdue = 0 OR o.ReceivedAt < UTC_TIMESTAMP(6) - INTERVAL 7 DAY)
   AND (v_search IS NULL
        OR o.ExternalReference LIKE CONCAT('%', v_search, '%')
        OR o.SKU LIKE CONCAT('%', v_search, '%')
        OR COALESCE(o.SerialNumber, '') LIKE CONCAT('%', v_search, '%'));

 SET v_offset = (p_page - 1) * p_page_size;

 SELECT v_total AS TotalRows, p_page AS Page, p_page_size AS PageSize,
        GREATEST(CEIL(v_total / p_page_size), 1) AS TotalPages;

 SELECT o.ReturnID, o.LineNumber, o.ExternalReference, o.ReceivedAt,
        o.SKU, o.ProductDescription, o.SerialNumber,
        o.ItemStatus, o.LocationCode, o.LocationName, o.DaysOpen
 FROM vw_open_items o
 WHERE (v_status IS NULL OR o.ItemStatus = v_status)
   AND (v_location IS NULL OR o.LocationCode = v_location)
   AND (v_overdue = 0 OR o.ReceivedAt < UTC_TIMESTAMP(6) - INTERVAL 7 DAY)
   AND (v_search IS NULL
        OR o.ExternalReference LIKE CONCAT('%', v_search, '%')
        OR o.SKU LIKE CONCAT('%', v_search, '%')
        OR COALESCE(o.SerialNumber, '') LIKE CONCAT('%', v_search, '%'))
 ORDER BY o.ReceivedAt, o.ReturnID, o.LineNumber
 LIMIT v_offset, p_page_size;
END$$

DELIMITER ;

SELECT ROUTINE_NAME FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE = 'PROCEDURE'
  AND ROUTINE_NAME IN ('sp_get_indicator_metadata','sp_get_workflow_metadata','sp_get_operational_dashboard','sp_get_open_items_page')
ORDER BY ROUTINE_NAME;
