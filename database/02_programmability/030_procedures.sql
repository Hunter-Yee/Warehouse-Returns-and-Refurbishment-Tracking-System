-- Warehouse Returns: controlled business procedures (MySQL 8.0.16+)
-- RUN AFTER schema, reference/workflow metadata, and staff accounts; run before triggers.
-- Actor identity comes from fn_audit_login() (either direct MySQL staff login or
-- wr_app_service acting on behalf of an authenticated AppUser via sp_set_app_context).
DELIMITER $$

-- ---------------------------------------------------------------------------
-- Two-identity context procedures for the Application Service (Scorecard Principle 3A).
-- Only wr_app_service may set or clear on-behalf-of context; direct staff logins cannot spoof it.

DROP PROCEDURE IF EXISTS sp_set_app_context$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_set_app_context(
 IN p_login VARCHAR(100),
 IN p_source VARCHAR(24)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_user_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_display VARCHAR(150) DEFAULT NULL;
 DECLARE v_source VARCHAR(24);
 DECLARE v_roles VARCHAR(255) DEFAULT NULL;

 IF SUBSTRING_INDEX(USER(), '@', 1) <> 'wr_app_service' THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO=50003, MESSAGE_TEXT='Only the application service account may set on-behalf-of context';
 END IF;

 SET p_login = TRIM(p_login);
 SET v_source = UPPER(COALESCE(NULLIF(TRIM(p_source), ''), 'UI'));
 IF v_source NOT IN ('UI', 'API', 'BATCH') THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Change source must be UI, API, or BATCH';
 END IF;

 SELECT u.UserID, u.DisplayName, GROUP_CONCAT(r.RoleCode ORDER BY r.RoleCode SEPARATOR ',')
 INTO v_user_id, v_display, v_roles
 FROM AppUser u
 JOIN UserRole ur ON ur.UserID = u.UserID
 JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
 WHERE u.LoginIdentifier = p_login AND u.IsActive = 1
 GROUP BY u.UserID, u.DisplayName
 LIMIT 1;

 IF v_user_id IS NULL THEN
  SET @wr_on_behalf_of = NULL;
  SET @wr_change_source = NULL;
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO=50003, MESSAGE_TEXT='Active staff user with an active role required';
 END IF;

 SET @wr_on_behalf_of = p_login;
 SET @wr_change_source = v_source;
 SELECT v_user_id AS UserID, p_login AS LoginIdentifier, v_display AS DisplayName,
        v_roles AS Roles, v_source AS ChangeSource;
END$$

DROP PROCEDURE IF EXISTS sp_clear_app_context$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_clear_app_context()
SQL SECURITY DEFINER
BEGIN
 SET @wr_on_behalf_of = NULL;
 SET @wr_change_source = NULL;
END$$

-- ---------------------------------------------------------------------------
-- Internal shared helpers (NOT granted to any application role).

DROP PROCEDURE IF EXISTS sp_internal_resolve_actor$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_internal_resolve_actor(
 IN p_role_code VARCHAR(32),
 OUT p_actor_id INT UNSIGNED
)
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_msg VARCHAR(128);
 DECLARE v_login VARCHAR(100);
 SET p_actor_id = NULL;
 SET v_login = fn_audit_login();
 IF v_login IS NOT NULL THEN
  SELECT u.UserID INTO p_actor_id
  FROM AppUser u
  JOIN UserRole ur ON ur.UserID = u.UserID
  JOIN Role r ON r.RoleID = ur.RoleID
  WHERE u.LoginIdentifier = v_login
    AND u.IsActive = 1 AND r.IsActive = 1 AND r.RoleCode = p_role_code
  LIMIT 1;
 END IF;
 IF p_actor_id IS NULL THEN
  SET v_msg = CONCAT('Active ', p_role_code, ' login required');
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO=50003, MESSAGE_TEXT=v_msg;
 END IF;
END$$

DROP PROCEDURE IF EXISTS sp_internal_validate_transition$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_internal_validate_transition(
 IN p_entity VARCHAR(32),
 IN p_action_code VARCHAR(40),
 IN p_from_status_id INT UNSIGNED,
 IN p_to_status_id INT UNSIGNED,
 IN p_actor_id INT UNSIGNED
)
SQL SECURITY DEFINER
READS SQL DATA
BEGIN
 DECLARE v_transition_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_req_role_id INT UNSIGNED DEFAULT NULL;

 SELECT wt.TransitionID, wt.RequiredRoleID
 INTO v_transition_id, v_req_role_id
 FROM WorkflowTransition wt
 WHERE wt.EntityName = p_entity
   AND wt.ActionCode = p_action_code
   AND wt.FromStatusID <=> p_from_status_id
   AND wt.ToStatusID = p_to_status_id
   AND wt.IsActive = 1
 LIMIT 1;

 IF v_transition_id IS NULL THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Workflow transition is disabled or not permitted';
 END IF;

 IF NOT EXISTS (
  SELECT 1 FROM UserRole ur
  JOIN Role r ON r.RoleID = ur.RoleID
  WHERE ur.UserID = p_actor_id AND ur.RoleID = v_req_role_id AND r.IsActive = 1
 ) THEN
  SIGNAL SQLSTATE '45003' SET MYSQL_ERRNO=50003, MESSAGE_TEXT='Actor does not hold required workflow transition role';
 END IF;
END$$

-- ---------------------------------------------------------------------------
-- Rejected-attempt audit (Scorecard Principle 2: "records rejected attempts too, in a way
-- that survives the rollback").
-- Every controlled business procedure's EXIT handler captures the error, ROLLs BACK the
-- business change, then calls this procedure, then RESIGNALs the original error unchanged.
-- Because this runs AFTER the rollback, in its own committed transaction, the AuditLog row
-- survives while the rejected change leaves no trace in the business tables or history.
--   Action     = 'REJECTED'
--   EntityName = the entity the attempt targeted; RecordKey = its key (ReturnID/LineNumber
--                where known, so the row is found by the same index as the item's other events)
--   OldValues  = NULL (nothing changed)
--   NewValues  = {Procedure, SqlState, ErrorNumber, Message, Attempted: {the parameters}}
-- AuditLog.UserID is required, so an attempt with no identifiable staff member (the setup
-- account, or wr_app_service without on-behalf-of context) is not logged; the caller still
-- receives the error. A failure to log never replaces the original error.
DROP PROCEDURE IF EXISTS sp_internal_log_rejection$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_internal_log_rejection(
 IN p_procedure VARCHAR(64),
 IN p_entity VARCHAR(64),
 IN p_record_key JSON,
 IN p_attempted JSON,
 IN p_sqlstate CHAR(5),
 IN p_errno INT,
 IN p_message TEXT
)
SQL SECURITY DEFINER
MODIFIES SQL DATA
BEGIN
 DECLARE v_user_id INT UNSIGNED DEFAULT NULL;
 DECLARE CONTINUE HANDLER FOR SQLEXCEPTION ROLLBACK;

 SET v_user_id = fn_audit_user_id();
 IF v_user_id IS NOT NULL THEN
  START TRANSACTION;
  INSERT INTO AuditLog(UserID, RecordedAt, Action, EntityName, RecordKey, OldValues, NewValues, TransactionID)
  VALUES (v_user_id, UTC_TIMESTAMP(6), 'REJECTED', p_entity, COALESCE(p_record_key, JSON_OBJECT()), NULL,
   JSON_OBJECT('Procedure', p_procedure, 'SqlState', p_sqlstate, 'ErrorNumber', p_errno,
               'Message', p_message, 'Attempted', p_attempted),
   fn_audit_transaction_id());
  COMMIT;
 END IF;
END$$

-- ---------------------------------------------------------------------------
-- Return Intake

-- sp_register_return_with_region: full intake. p_region_code is the ReferenceValue 'Region'
-- code the return came from (NULL allowed = not captured). sp_register_return below keeps the
-- original two-argument signature for existing callers and passes NULL.
DROP PROCEDURE IF EXISTS sp_register_return_with_region$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_register_return_with_region(
 IN p_external_ref VARCHAR(100),
 IN p_region_code VARCHAR(32),
 IN p_items JSON
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_region_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_return_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_item_count INT DEFAULT 0;
 DECLARE v_idx INT DEFAULT 0;
 DECLARE v_sku VARCHAR(64);
 DECLARE v_serial VARCHAR(100);
 DECLARE v_reason_code VARCHAR(32);
 DECLARE v_location_code VARCHAR(40);
 DECLARE v_product_id INT UNSIGNED;
 DECLARE v_serial_req TINYINT(1);
 DECLARE v_reason_id INT UNSIGNED;
 DECLARE v_status_id INT UNSIGNED;
 DECLARE v_location_id INT UNSIGNED;
 DECLARE v_open_serial_count INT DEFAULT 0;
 DECLARE v_tx VARCHAR(64);
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_register_return_with_region', 'ReturnHeader',
   JSON_OBJECT('ExternalReference',p_external_ref),
   JSON_OBJECT('ExternalReference',p_external_ref,'Region',p_region_code,'Items',p_items),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;

 SET p_external_ref = TRIM(p_external_ref);
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Receiving', v_actor);

 IF p_external_ref IS NULL OR TRIM(p_external_ref)='' THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='External reference is required';
 END IF;

 IF EXISTS (SELECT 1 FROM ReturnHeader WHERE ExternalReference=p_external_ref) THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Duplicate external reference';
 END IF;

 IF p_items IS NULL OR JSON_TYPE(p_items) <> 'ARRAY' THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Items array is required';
 END IF;

 SET v_item_count = JSON_LENGTH(p_items);
 IF v_item_count = 0 THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Return must contain at least one item line';
 END IF;

 SELECT ReferenceValueID INTO v_status_id FROM ReferenceValue
 WHERE Domain='ItemStatus' AND Code='AwaitingInspection' AND IsActive=1 LIMIT 1;
 IF v_status_id IS NULL THEN
  SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active AwaitingInspection status';
 END IF;

 CALL sp_internal_validate_transition('ReturnItem', 'REGISTER_RETURN', NULL, v_status_id, v_actor);

 SET p_region_code = NULLIF(TRIM(p_region_code), '');
 IF p_region_code IS NOT NULL THEN
  SELECT ReferenceValueID INTO v_region_id FROM ReferenceValue
  WHERE Domain='Region' AND Code=p_region_code AND IsActive=1 LIMIT 1;
  IF v_region_id IS NULL THEN
   SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive region';
  END IF;
 END IF;

 INSERT INTO ReturnHeader(ExternalReference, ReceivedAt, ReceivingUserID, RegionID)
 VALUES (p_external_ref, UTC_TIMESTAMP(6), v_actor, v_region_id);
 SET v_return_id = LAST_INSERT_ID();
 SET v_tx = fn_audit_transaction_id();

 WHILE v_idx < v_item_count DO
  SET v_sku = TRIM(JSON_UNQUOTE(JSON_EXTRACT(p_items, CONCAT('$[', v_idx, '].sku'))));
  SET v_serial = JSON_UNQUOTE(JSON_EXTRACT(p_items, CONCAT('$[', v_idx, '].serial')));
  IF v_serial = 'null' OR TRIM(v_serial) = '' THEN
   SET v_serial = NULL;
  ELSE
   SET v_serial = UPPER(TRIM(v_serial));
  END IF;
  SET v_reason_code = TRIM(JSON_UNQUOTE(JSON_EXTRACT(p_items, CONCAT('$[', v_idx, '].reason'))));
  SET v_location_code = TRIM(JSON_UNQUOTE(JSON_EXTRACT(p_items, CONCAT('$[', v_idx, '].location'))));
  IF v_location_code IS NULL OR v_location_code = 'null' OR v_location_code = '' THEN
   SET v_location_code = 'INT-01';
  END IF;

  SET v_product_id = NULL;
  SET v_serial_req = NULL;
  SELECT ProductID, SerialRequired INTO v_product_id, v_serial_req
  FROM Product WHERE SKU=v_sku AND IsActive=1 FOR UPDATE;
  IF v_product_id IS NULL THEN
   SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive product SKU';
  END IF;

  IF v_serial_req = 1 AND v_serial IS NULL THEN
   SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Serial number required for this product';
  END IF;

  IF v_serial IS NOT NULL THEN
   -- Locking read: after waiting on the Product row lock above, a plain (snapshot) read would
   -- still miss a unit the other session just committed, letting both intakes succeed.
   SELECT COUNT(*) INTO v_open_serial_count
   FROM ReturnItem
   WHERE ProductID=v_product_id AND SerialNumber=v_serial AND CompletionAt IS NULL
   FOR UPDATE;
   IF v_open_serial_count > 0 THEN
    SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Product and serial number already has an open return item';
   END IF;
  END IF;

  SET v_reason_id = NULL;
  SELECT ReferenceValueID INTO v_reason_id FROM ReferenceValue
  WHERE Domain='ReturnReason' AND Code=v_reason_code AND IsActive=1 LIMIT 1;
  IF v_reason_id IS NULL THEN
   SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive return reason';
  END IF;

  SET v_location_id = NULL;
  SELECT LocationID INTO v_location_id FROM Location
  WHERE LocationCode=v_location_code AND IsActive=1 LIMIT 1;
  IF v_location_id IS NULL THEN
   SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive location';
  END IF;

  INSERT INTO ReturnItem(ReturnID, LineNumber, ProductID, SerialNumber, ReturnReasonID, ItemStatusID, CurrentLocationID)
  VALUES (v_return_id, v_idx + 1, v_product_id, v_serial, v_reason_id, v_status_id, v_location_id);

  INSERT INTO AuditLog(UserID, RecordedAt, Action, EntityName, RecordKey, OldValues, NewValues, TransactionID)
  VALUES (v_actor, UTC_TIMESTAMP(6), 'ITEM_INTAKE', 'ReturnItem',
   JSON_OBJECT('ReturnID', v_return_id, 'LineNumber', v_idx + 1), NULL,
   JSON_OBJECT('SKU', v_sku, 'SerialNumber', v_serial, 'Status', 'AwaitingInspection', 'Location', v_location_code), v_tx);

  SET v_idx = v_idx + 1;
 END WHILE;

 INSERT INTO AuditLog(UserID, RecordedAt, Action, EntityName, RecordKey, OldValues, NewValues, TransactionID)
 VALUES (v_actor, UTC_TIMESTAMP(6), 'RETURN_REGISTERED', 'ReturnHeader',
  JSON_OBJECT('ReturnID', v_return_id), NULL,
  JSON_OBJECT('ExternalReference', p_external_ref, 'Region', p_region_code, 'ItemCount', v_item_count), v_tx);

 COMMIT;
 SELECT v_return_id AS ReturnID;
END$$

DROP PROCEDURE IF EXISTS sp_register_return$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_register_return(
 IN p_external_ref VARCHAR(100),
 IN p_items JSON
)
SQL SECURITY DEFINER
BEGIN
 CALL sp_register_return_with_region(p_external_ref, NULL, p_items);
END$$

DROP PROCEDURE IF EXISTS sp_register_single_return$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_register_single_return(
 IN p_external_ref VARCHAR(100),
 IN p_sku VARCHAR(64),
 IN p_serial VARCHAR(100),
 IN p_reason_code VARCHAR(32),
 IN p_location_code VARCHAR(40)
)
SQL SECURITY DEFINER
BEGIN
 CALL sp_register_return(
  p_external_ref,
  JSON_ARRAY(JSON_OBJECT('sku', p_sku, 'serial', p_serial, 'reason', p_reason_code, 'location', p_location_code))
 );
END$$

-- ---------------------------------------------------------------------------
-- Inspections & Disposition Approval

DROP PROCEDURE IF EXISTS sp_record_initial_inspection$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_record_initial_inspection(
 IN p_return_id INT UNSIGNED,
 IN p_line_number SMALLINT UNSIGNED,
 IN p_grade_code VARCHAR(32),
 IN p_result_code VARCHAR(32),
 IN p_notes TEXT
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_status_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_status VARCHAR(32) DEFAULT NULL;
 DECLARE v_grade INT UNSIGNED DEFAULT NULL;
 DECLARE v_result INT UNSIGNED DEFAULT NULL;
 DECLARE v_type INT UNSIGNED DEFAULT NULL;
 DECLARE v_next_status INT UNSIGNED DEFAULT NULL;
 DECLARE v_inspection_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_tx VARCHAR(64);
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_record_initial_inspection', 'Inspection',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line_number),
   JSON_OBJECT('Grade',p_grade_code,'Result',p_result_code,'Notes',p_notes),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Inspector', v_actor);

 SELECT i.ItemStatusID, rv.Code INTO v_status_id, v_status FROM ReturnItem i
 JOIN ReferenceValue rv ON rv.ReferenceValueID=i.ItemStatusID AND rv.Domain='ItemStatus'
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line_number FOR UPDATE;
 IF v_status IS NULL OR v_status <> 'AwaitingInspection' THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item must be awaiting initial inspection';
 END IF;

 SELECT ReferenceValueID INTO v_grade FROM ReferenceValue
 WHERE Domain='ConditionGrade' AND Code=p_grade_code AND IsActive=1 LIMIT 1;
 SELECT ReferenceValueID INTO v_result FROM ReferenceValue
 WHERE Domain='InspectionResult' AND Code=p_result_code AND IsActive=1 LIMIT 1;
 SELECT ReferenceValueID INTO v_type FROM ReferenceValue
 WHERE Domain='InspectionType' AND Code='Initial' AND IsActive=1 LIMIT 1;
 IF v_grade IS NULL OR v_result IS NULL OR v_type IS NULL THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive inspection reference value';
 END IF;

 IF p_result_code IN ('Pass','Fail') THEN
  SELECT ReferenceValueID INTO v_next_status FROM ReferenceValue
  WHERE Domain='ItemStatus' AND Code='AwaitingDecision' AND IsActive=1 LIMIT 1;
  IF v_next_status IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active AwaitingDecision status'; END IF;
  CALL sp_internal_validate_transition('ReturnItem', 'INITIAL_INSPECT_CONCLUSIVE', v_status_id, v_next_status, v_actor);
 ELSE
  CALL sp_internal_validate_transition('ReturnItem', 'INITIAL_INSPECT_INCONCLUSIVE', v_status_id, v_status_id, v_actor);
 END IF;

 INSERT INTO Inspection (ReturnID,LineNumber,InspectorUserID,InspectedAt,
 InspectionTypeID,ConditionGradeID,InspectionResultID,Notes,WorkOrderNumber)
 VALUES (p_return_id,p_line_number,v_actor,UTC_TIMESTAMP(6),v_type,v_grade,v_result,p_notes,NULL);
 SET v_inspection_id=LAST_INSERT_ID();
 SET v_tx=fn_audit_transaction_id();
 IF p_result_code IN ('Pass','Fail') THEN
  UPDATE ReturnItem SET ItemStatusID=v_next_status
  WHERE ReturnID=p_return_id AND LineNumber=p_line_number;
 END IF;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES (v_actor,UTC_TIMESTAMP(6),'INSPECTION_CREATED','Inspection',
 JSON_OBJECT('InspectionID',v_inspection_id),NULL,
 JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line_number,'Grade',p_grade_code,
 'Result',p_result_code,'Type','Initial','NewItemStatus',IF(p_result_code='Inconclusive','AwaitingInspection','AwaitingDecision')),v_tx);
 COMMIT;
 SELECT v_inspection_id AS InspectionID;
 IF p_result_code = 'Inconclusive' THEN
  SIGNAL SQLSTATE '01000' SET MYSQL_ERRNO=51000, MESSAGE_TEXT='Inconclusive result: the item still awaits a conclusive Initial inspection';
 END IF;
END$$

DROP PROCEDURE IF EXISTS sp_approve_disposition$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_approve_disposition(
 IN p_return_id INT UNSIGNED, IN p_line_number SMALLINT UNSIGNED,
 IN p_outcome VARCHAR(32), IN p_amount DECIMAL(12,2)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_status_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_status VARCHAR(32) DEFAULT NULL;
 DECLARE v_outcome_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_new_status_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_action_code VARCHAR(40) DEFAULT NULL;
 DECLARE v_inspection_grade VARCHAR(32) DEFAULT NULL;
 DECLARE v_inspection_result VARCHAR(32) DEFAULT NULL;
 DECLARE v_inspection_type VARCHAR(32) DEFAULT NULL;
 DECLARE v_inspection_order INT UNSIGNED DEFAULT NULL;
 DECLARE v_latest_order INT UNSIGNED DEFAULT NULL;
 DECLARE v_tx VARCHAR(64);
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_approve_disposition', 'ReturnItem',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line_number),
   JSON_OBJECT('Outcome',p_outcome,'Amount',p_amount),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT i.ItemStatusID, s.Code INTO v_status_id, v_status FROM ReturnItem i
 JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID AND s.Domain='ItemStatus'
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line_number FOR UPDATE;
 IF v_status IS NULL OR v_status <> 'AwaitingDecision' THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item must await manager decision'; END IF;
 IF p_outcome NOT IN ('Repair','Restock','Liquidate','Dispose') THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid outcome'; END IF;
 IF p_outcome IN ('Restock','Liquidate','Dispose') AND (p_amount IS NULL OR p_amount < 0) THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Disposition outcome requires a non-negative amount'; END IF;
 IF p_outcome = 'Repair' AND p_amount IS NOT NULL AND p_amount < 0 THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Repair amount cannot be negative'; END IF;
 SELECT ReferenceValueID INTO v_outcome_id FROM ReferenceValue
 WHERE Domain='Disposition' AND Code=p_outcome AND IsActive=1 LIMIT 1;
 SELECT ReferenceValueID INTO v_new_status_id FROM ReferenceValue
 WHERE Domain='ItemStatus' AND Code=CASE p_outcome
 WHEN 'Repair' THEN 'ApprovedForRepair' WHEN 'Restock' THEN 'ApprovedForRestock'
 WHEN 'Liquidate' THEN 'ApprovedForLiquidation' WHEN 'Dispose' THEN 'ApprovedForDisposal' END
 AND IsActive=1 LIMIT 1;
 IF v_outcome_id IS NULL OR v_new_status_id IS NULL THEN
  SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active disposition/status'; END IF;

 SET v_action_code = CASE p_outcome
  WHEN 'Repair' THEN 'APPROVE_REPAIR' WHEN 'Restock' THEN 'APPROVE_RESTOCK'
  WHEN 'Liquidate' THEN 'APPROVE_LIQUIDATE' WHEN 'Dispose' THEN 'APPROVE_DISPOSE' END;
 CALL sp_internal_validate_transition('ReturnItem', v_action_code, v_status_id, v_new_status_id, v_actor);

 -- Most recent inspection determines eligibility; tie-break on InspectionID.
 SELECT g.Code,res.Code,typ.Code,ins.WorkOrderNumber
 INTO v_inspection_grade,v_inspection_result,v_inspection_type,v_inspection_order
 FROM Inspection ins
 JOIN ReferenceValue g ON g.ReferenceValueID=ins.ConditionGradeID AND g.Domain='ConditionGrade'
 JOIN ReferenceValue res ON res.ReferenceValueID=ins.InspectionResultID AND res.Domain='InspectionResult'
 JOIN ReferenceValue typ ON typ.ReferenceValueID=ins.InspectionTypeID AND typ.Domain='InspectionType'
 WHERE ins.ReturnID=p_return_id AND ins.LineNumber=p_line_number
 ORDER BY ins.InspectedAt DESC,ins.InspectionID DESC LIMIT 1;
 IF v_inspection_result IS NULL OR v_inspection_result='Inconclusive' THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Conclusive inspection required'; END IF;
 IF p_outcome='Restock' AND (v_inspection_result<>'Pass' OR v_inspection_grade NOT IN ('A','B')) THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Restock requires latest Pass and grade A/B'; END IF;
 SELECT MAX(WorkOrderNumber) INTO v_latest_order FROM WorkOrder
 WHERE ReturnID=p_return_id AND LineNumber=p_line_number AND CompletedAt IS NOT NULL;
 IF p_outcome='Restock' AND v_latest_order IS NOT NULL
 AND (v_inspection_order IS NULL OR v_inspection_order<>v_latest_order
      OR v_inspection_type NOT IN ('PostRepair','Final')) THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Restock requires check of latest completed repair'; END IF;
 IF p_outcome='Repair' AND EXISTS (
   SELECT 1 FROM WorkOrder wo JOIN ReferenceValue ws ON ws.ReferenceValueID=wo.WorkOrderStatusID
   WHERE wo.ReturnID=p_return_id AND wo.LineNumber=p_line_number
     AND ws.Domain='WorkOrderStatus' AND ws.Code IN ('Open','InProgress')) THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Active repair order already exists'; END IF;
 UPDATE ReturnItem SET ItemStatusID=v_new_status_id,ApprovedOutcomeID=v_outcome_id,
 ApprovedByUserID=v_actor,ApprovedAt=UTC_TIMESTAMP(6),
 RestockEstimatedValue=IF(p_outcome='Restock',p_amount,NULL),
 LiquidationProceeds=IF(p_outcome='Liquidate',p_amount,NULL),
 DisposalCost=IF(p_outcome='Dispose',p_amount,NULL)
 WHERE ReturnID=p_return_id AND LineNumber=p_line_number;
 SET v_tx=fn_audit_transaction_id();
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES (v_actor,UTC_TIMESTAMP(6),'DISPOSITION_APPROVED','ReturnItem',
 JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line_number),
 JSON_OBJECT('ItemStatus','AwaitingDecision'),
 JSON_OBJECT('Outcome',p_outcome,'Amount',IF(p_outcome='Repair',NULL,p_amount)),v_tx);
 COMMIT;
END$$

-- ---------------------------------------------------------------------------
-- Repair Orders & Post-Repair / Final Inspections

DROP PROCEDURE IF EXISTS sp_assign_repair$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_assign_repair(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED, IN p_technician_id INT UNSIGNED)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_open INT DEFAULT 0;
 DECLARE v_next INT UNSIGNED;
 DECLARE v_status_id INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_assign_repair', 'WorkOrder',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('TechnicianUserID',p_technician_id),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT rv.Code INTO v_state FROM ReturnItem i JOIN ReferenceValue rv ON rv.ReferenceValueID=i.ItemStatusID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 IF v_state IS NULL OR v_state <> 'ApprovedForRepair' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item must be approved for repair'; END IF;
 IF NOT EXISTS (SELECT 1 FROM AppUser u JOIN UserRole ur ON ur.UserID=u.UserID JOIN Role r ON r.RoleID=ur.RoleID
 WHERE u.UserID=p_technician_id AND u.IsActive=1 AND r.RoleCode='Technician' AND r.IsActive=1)
 THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Technician must be active and assigned Technician role'; END IF;
 SELECT COUNT(*) INTO v_open FROM WorkOrder w JOIN ReferenceValue s ON s.ReferenceValueID=w.WorkOrderStatusID
 WHERE w.ReturnID=p_return_id AND w.LineNumber=p_line AND s.Domain='WorkOrderStatus' AND s.Code IN ('Open','InProgress');
 IF v_open>0 THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='An active work order already exists'; END IF;
 SELECT COALESCE(MAX(WorkOrderNumber),0)+1 INTO v_next FROM WorkOrder WHERE ReturnID=p_return_id AND LineNumber=p_line;
 SELECT ReferenceValueID INTO v_status_id FROM ReferenceValue WHERE Domain='WorkOrderStatus' AND Code='Open' AND IsActive=1;
 IF v_status_id IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Open status missing'; END IF;
 CALL sp_internal_validate_transition('WorkOrder', 'ASSIGN_REPAIR', NULL, v_status_id, v_actor);
 INSERT INTO WorkOrder(ReturnID,LineNumber,WorkOrderNumber,AssignedTechnicianUserID,WorkOrderStatusID,CreatedAt,TotalLaborCost,TotalPartsCost)
 VALUES(p_return_id,p_line,v_next,p_technician_id,v_status_id,UTC_TIMESTAMP(6),0,0);
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'REPAIR_ASSIGNED','WorkOrder',JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',v_next),NULL,
 JSON_OBJECT('TechnicianUserID',p_technician_id,'Status','Open'),fn_audit_transaction_id());
 COMMIT;
 SELECT v_next AS WorkOrderNumber;
END$$

DROP PROCEDURE IF EXISTS sp_start_repair$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_start_repair(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED, IN p_order INT UNSIGNED)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_state_id INT UNSIGNED DEFAULT NULL; DECLARE v_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_order_state_id INT UNSIGNED DEFAULT NULL; DECLARE v_order_state VARCHAR(32) DEFAULT NULL; DECLARE v_owner INT UNSIGNED DEFAULT NULL;
 DECLARE v_wstatus INT UNSIGNED; DECLARE v_istatus INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_start_repair', 'WorkOrder',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',p_order),
   JSON_OBJECT('WorkOrderNumber',p_order),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Technician', v_actor);

 SELECT i.ItemStatusID, s.Code INTO v_state_id, v_state FROM ReturnItem i JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 SELECT w.AssignedTechnicianUserID, w.WorkOrderStatusID, s.Code INTO v_owner, v_order_state_id, v_order_state FROM WorkOrder w
 JOIN ReferenceValue s ON s.ReferenceValueID=w.WorkOrderStatusID
 WHERE w.ReturnID=p_return_id AND w.LineNumber=p_line AND w.WorkOrderNumber=p_order FOR UPDATE;
 IF v_state IS NULL OR v_state <> 'ApprovedForRepair' OR v_owner IS NULL OR v_owner<>v_actor OR v_order_state<>'Open'
 THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Order not open, assigned to actor, or item not repair-approved'; END IF;
 SELECT ReferenceValueID INTO v_wstatus FROM ReferenceValue WHERE Domain='WorkOrderStatus' AND Code='InProgress' AND IsActive=1;
 SELECT ReferenceValueID INTO v_istatus FROM ReferenceValue WHERE Domain='ItemStatus' AND Code='InRepair' AND IsActive=1;
 IF v_wstatus IS NULL OR v_istatus IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Required status missing'; END IF;
 CALL sp_internal_validate_transition('WorkOrder', 'START_REPAIR', v_order_state_id, v_wstatus, v_actor);
 CALL sp_internal_validate_transition('ReturnItem', 'START_REPAIR', v_state_id, v_istatus, v_actor);
 UPDATE WorkOrder SET WorkOrderStatusID=v_wstatus,StartedAt=UTC_TIMESTAMP(6) WHERE ReturnID=p_return_id AND LineNumber=p_line AND WorkOrderNumber=p_order;
 UPDATE ReturnItem SET ItemStatusID=v_istatus WHERE ReturnID=p_return_id AND LineNumber=p_line;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'REPAIR_STARTED','WorkOrder',JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',p_order),
 JSON_OBJECT('Status','Open'),JSON_OBJECT('Status','InProgress'),fn_audit_transaction_id());
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_complete_repair$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_complete_repair(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED, IN p_order INT UNSIGNED,
 IN p_details TEXT, IN p_labor DECIMAL(12,2), IN p_parts DECIMAL(12,2))
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_state_id INT UNSIGNED DEFAULT NULL; DECLARE v_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_order_state_id INT UNSIGNED DEFAULT NULL; DECLARE v_order_state VARCHAR(32) DEFAULT NULL; DECLARE v_owner INT UNSIGNED DEFAULT NULL;
 DECLARE v_wstatus INT UNSIGNED; DECLARE v_istatus INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_complete_repair', 'WorkOrder',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',p_order),
   JSON_OBJECT('WorkOrderNumber',p_order,'Details',p_details,'Labor',p_labor,'Parts',p_parts),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_labor IS NULL OR p_parts IS NULL OR p_labor<0 OR p_parts<0 THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Costs must be nonnegative'; END IF;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Technician', v_actor);

 SELECT i.ItemStatusID, s.Code INTO v_state_id, v_state FROM ReturnItem i JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 SELECT w.AssignedTechnicianUserID, w.WorkOrderStatusID, s.Code INTO v_owner, v_order_state_id, v_order_state FROM WorkOrder w
 JOIN ReferenceValue s ON s.ReferenceValueID=w.WorkOrderStatusID
 WHERE w.ReturnID=p_return_id AND w.LineNumber=p_line AND w.WorkOrderNumber=p_order FOR UPDATE;
 IF v_state IS NULL OR v_state<>'InRepair' OR v_owner IS NULL OR v_owner<>v_actor OR v_order_state<>'InProgress'
 THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only assigned technician can complete an in-progress order'; END IF;
 SELECT ReferenceValueID INTO v_wstatus FROM ReferenceValue WHERE Domain='WorkOrderStatus' AND Code='Completed' AND IsActive=1;
 SELECT ReferenceValueID INTO v_istatus FROM ReferenceValue WHERE Domain='ItemStatus' AND Code='AwaitingFinalInspection' AND IsActive=1;
 IF v_wstatus IS NULL OR v_istatus IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Required status missing'; END IF;
 CALL sp_internal_validate_transition('WorkOrder', 'COMPLETE_REPAIR', v_order_state_id, v_wstatus, v_actor);
 CALL sp_internal_validate_transition('ReturnItem', 'COMPLETE_REPAIR', v_state_id, v_istatus, v_actor);
 UPDATE WorkOrder SET WorkOrderStatusID=v_wstatus,CompletedAt=UTC_TIMESTAMP(6),WorkDetails=p_details,TotalLaborCost=p_labor,TotalPartsCost=p_parts
 WHERE ReturnID=p_return_id AND LineNumber=p_line AND WorkOrderNumber=p_order;
 UPDATE ReturnItem SET ItemStatusID=v_istatus WHERE ReturnID=p_return_id AND LineNumber=p_line;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'REPAIR_COMPLETED','WorkOrder',JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',p_order),
 JSON_OBJECT('Status','InProgress'),JSON_OBJECT('Status','Completed','Labor',p_labor,'Parts',p_parts),fn_audit_transaction_id());
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_record_postrepair_inspection$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_record_postrepair_inspection(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED,
 IN p_order INT UNSIGNED, IN p_grade VARCHAR(32), IN p_result VARCHAR(32), IN p_notes TEXT)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_state_id INT UNSIGNED DEFAULT NULL; DECLARE v_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_order_completed DATETIME(6) DEFAULT NULL; DECLARE v_latest INT UNSIGNED DEFAULT NULL;
 DECLARE v_grade_id INT UNSIGNED DEFAULT NULL; DECLARE v_result_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_type_id INT UNSIGNED DEFAULT NULL; DECLARE v_next INT UNSIGNED DEFAULT NULL;
 DECLARE v_inspection INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_record_postrepair_inspection', 'Inspection',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('WorkOrderNumber',p_order,'Grade',p_grade,'Result',p_result,'Notes',p_notes),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Inspector', v_actor);

 SELECT i.ItemStatusID, s.Code INTO v_state_id, v_state FROM ReturnItem i JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 IF v_state IS NULL OR v_state<>'AwaitingFinalInspection' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item not awaiting repair inspection'; END IF;
 SELECT CompletedAt INTO v_order_completed FROM WorkOrder WHERE ReturnID=p_return_id AND LineNumber=p_line AND WorkOrderNumber=p_order;
 SELECT WorkOrderNumber INTO v_latest FROM WorkOrder WHERE ReturnID=p_return_id AND LineNumber=p_line AND CompletedAt IS NOT NULL
 ORDER BY CompletedAt DESC, WorkOrderNumber DESC LIMIT 1;
 IF v_order_completed IS NULL OR v_latest IS NULL OR v_latest<>p_order THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Inspection must reference latest completed order'; END IF;
 SELECT ReferenceValueID INTO v_grade_id FROM ReferenceValue WHERE Domain='ConditionGrade' AND Code=p_grade AND IsActive=1;
 SELECT ReferenceValueID INTO v_result_id FROM ReferenceValue WHERE Domain='InspectionResult' AND Code=p_result AND IsActive=1;
 SELECT ReferenceValueID INTO v_type_id FROM ReferenceValue WHERE Domain='InspectionType' AND Code='PostRepair' AND IsActive=1;
 IF v_grade_id IS NULL OR v_result_id IS NULL OR v_type_id IS NULL THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid inspection grade/result/type'; END IF;
 IF p_result IN ('Pass','Fail') THEN
  SELECT ReferenceValueID INTO v_next FROM ReferenceValue WHERE Domain='ItemStatus' AND Code='AwaitingDecision' AND IsActive=1;
  IF v_next IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='AwaitingDecision status missing'; END IF;
  CALL sp_internal_validate_transition('ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', v_state_id, v_next, v_actor);
 ELSE
  CALL sp_internal_validate_transition('ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', v_state_id, v_state_id, v_actor);
 END IF;
 INSERT INTO Inspection(ReturnID,LineNumber,InspectorUserID,InspectedAt,InspectionTypeID,ConditionGradeID,InspectionResultID,Notes,WorkOrderNumber)
 VALUES(p_return_id,p_line,v_actor,UTC_TIMESTAMP(6),v_type_id,v_grade_id,v_result_id,p_notes,p_order);
 SET v_inspection=LAST_INSERT_ID();
 IF p_result IN ('Pass','Fail') THEN
  UPDATE ReturnItem SET ItemStatusID=v_next WHERE ReturnID=p_return_id AND LineNumber=p_line;
 END IF;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'INSPECTION_CREATED','Inspection',JSON_OBJECT('InspectionID',v_inspection),NULL,
 JSON_OBJECT('Type','PostRepair','WorkOrderNumber',p_order,'Result',p_result,'Grade',p_grade),fn_audit_transaction_id());
 COMMIT;
 SELECT v_inspection AS InspectionID;
 IF p_result = 'Inconclusive' THEN
  SIGNAL SQLSTATE '01000' SET MYSQL_ERRNO=51000, MESSAGE_TEXT='Inconclusive result: another linked check is required';
 END IF;
END$$

DROP PROCEDURE IF EXISTS sp_record_final_inspection$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_record_final_inspection(
 IN p_return_id INT UNSIGNED,
 IN p_line SMALLINT UNSIGNED,
 IN p_grade VARCHAR(32),
 IN p_result VARCHAR(32),
 IN p_notes TEXT
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_state_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_latest INT UNSIGNED DEFAULT NULL;
 DECLARE v_grade_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_result_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_type_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_next INT UNSIGNED DEFAULT NULL;
 DECLARE v_inspection INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_record_final_inspection', 'Inspection',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('Grade',p_grade,'Result',p_result,'Notes',p_notes),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;

 START TRANSACTION;

 CALL sp_internal_resolve_actor('Inspector', v_actor);

 SELECT i.ItemStatusID, s.Code INTO v_state_id, v_state FROM ReturnItem i
 JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 IF v_state IS NULL OR v_state NOT IN ('AwaitingFinalInspection','AwaitingDecision') THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item must be in AwaitingFinalInspection or AwaitingDecision';
 END IF;

 SELECT WorkOrderNumber INTO v_latest FROM WorkOrder
 WHERE ReturnID=p_return_id AND LineNumber=p_line AND CompletedAt IS NOT NULL
 ORDER BY CompletedAt DESC, WorkOrderNumber DESC LIMIT 1;

 SELECT ReferenceValueID INTO v_grade_id FROM ReferenceValue
 WHERE Domain='ConditionGrade' AND Code=p_grade AND IsActive=1;
 SELECT ReferenceValueID INTO v_result_id FROM ReferenceValue
 WHERE Domain='InspectionResult' AND Code=p_result AND IsActive=1;
 SELECT ReferenceValueID INTO v_type_id FROM ReferenceValue
 WHERE Domain='InspectionType' AND Code='Final' AND IsActive=1;
 IF v_grade_id IS NULL OR v_result_id IS NULL OR v_type_id IS NULL THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid inspection grade/result/type';
 END IF;

 IF v_state = 'AwaitingFinalInspection' AND p_result IN ('Pass','Fail') THEN
  SELECT ReferenceValueID INTO v_next FROM ReferenceValue
  WHERE Domain='ItemStatus' AND Code='AwaitingDecision' AND IsActive=1;
  IF v_next IS NULL THEN
   SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='AwaitingDecision status missing';
  END IF;
  CALL sp_internal_validate_transition('ReturnItem', 'FINAL_INSPECT_REPAIRED', v_state_id, v_next, v_actor);
 ELSEIF v_state = 'AwaitingFinalInspection' THEN
  CALL sp_internal_validate_transition('ReturnItem', 'FINAL_INSPECT_INCONCLUSIVE', v_state_id, v_state_id, v_actor);
 ELSE
  CALL sp_internal_validate_transition('ReturnItem', 'FINAL_INSPECT_RECHECK', v_state_id, v_state_id, v_actor);
 END IF;

 INSERT INTO Inspection(ReturnID,LineNumber,InspectorUserID,InspectedAt,InspectionTypeID,ConditionGradeID,InspectionResultID,Notes,WorkOrderNumber)
 VALUES(p_return_id,p_line,v_actor,UTC_TIMESTAMP(6),v_type_id,v_grade_id,v_result_id,p_notes,v_latest);
 SET v_inspection=LAST_INSERT_ID();

 IF v_state = 'AwaitingFinalInspection' AND p_result IN ('Pass','Fail') THEN
  UPDATE ReturnItem SET ItemStatusID=v_next
  WHERE ReturnID=p_return_id AND LineNumber=p_line;
 END IF;

 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'INSPECTION_CREATED','Inspection',
  JSON_OBJECT('InspectionID',v_inspection),NULL,
  JSON_OBJECT('Type','Final','WorkOrderNumber',v_latest,'Result',p_result,'Grade',p_grade),fn_audit_transaction_id());

 COMMIT;
 SELECT v_inspection AS InspectionID;
END$$

-- ---------------------------------------------------------------------------
-- Physical Movements

DROP PROCEDURE IF EXISTS sp_move_item$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_move_item(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED,
 IN p_source INT UNSIGNED, IN p_destination INT UNSIGNED, IN p_type VARCHAR(32), IN p_notes TEXT)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_movement_id BIGINT UNSIGNED;
 DECLARE v_current INT UNSIGNED DEFAULT NULL; DECLARE v_move_type INT UNSIGNED DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_move_item', 'ReturnItem',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('SourceLocationID',p_source,'DestinationLocationID',p_destination,'MovementType',p_type,'Notes',p_notes),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Receiving', v_actor);

 SELECT CurrentLocationID INTO v_current FROM ReturnItem WHERE ReturnID=p_return_id AND LineNumber=p_line FOR UPDATE;
 IF v_current IS NULL OR v_current<>p_source OR p_source=p_destination THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Invalid item/source/destination'; END IF;
 SELECT ReferenceValueID INTO v_move_type FROM ReferenceValue WHERE Domain='MovementType' AND Code=p_type AND IsActive=1;
 IF v_move_type IS NULL THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid movement type'; END IF;
 -- BEFORE/AFTER triggers perform workflow/destination/status checks, location update, and movement audit.
 INSERT INTO InventoryMovement(ReturnID,LineNumber,SourceLocationID,DestinationLocationID,MovedAt,MovedByUserID,MovementTypeID,Notes)
 VALUES(p_return_id,p_line,p_source,p_destination,UTC_TIMESTAMP(6),v_actor,v_move_type,p_notes);
 SET v_movement_id=LAST_INSERT_ID();
 COMMIT;
 SELECT v_movement_id AS MovementID;
END$$

-- ---------------------------------------------------------------------------
-- Vendor Claims

DROP PROCEDURE IF EXISTS sp_submit_claim$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_submit_claim(IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED,
 IN p_requested DECIMAL(12,2), IN p_reference VARCHAR(150))
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_completed DATETIME(6);
 DECLARE v_vendor INT UNSIGNED; DECLARE v_status INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_submit_claim', 'VendorClaim',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('RequestedAmount',p_requested,'VendorReference',p_reference),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_requested IS NULL OR p_requested<=0 THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Claim amount must be positive'; END IF;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT i.CompletionAt,p.VendorID INTO v_completed,v_vendor FROM ReturnItem i JOIN Product p ON p.ProductID=i.ProductID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 IF v_vendor IS NULL OR v_completed IS NOT NULL THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Cannot claim missing or closed item'; END IF;
 IF EXISTS (SELECT 1 FROM VendorClaim WHERE ReturnID=p_return_id AND LineNumber=p_line) THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Item already has a vendor claim (one per item lifetime)';
 END IF;
 SELECT ReferenceValueID INTO v_status FROM ReferenceValue WHERE Domain='ClaimStatus' AND Code='Submitted' AND IsActive=1;
 IF v_status IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Submitted status missing'; END IF;
 CALL sp_internal_validate_transition('VendorClaim', 'SUBMIT_CLAIM', NULL, v_status, v_actor);
 INSERT INTO VendorClaim(ReturnID,LineNumber,VendorID,RequestedAmount,ClaimStatusID,SubmittedAt,RecordedByUserID,ClaimReference)
 VALUES(p_return_id,p_line,v_vendor,p_requested,v_status,UTC_TIMESTAMP(6),v_actor,p_reference);
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'CLAIM_SUBMITTED','VendorClaim',JSON_OBJECT('ClaimID',LAST_INSERT_ID()),NULL,
 JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'RequestedAmount',p_requested),fn_audit_transaction_id());
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_approve_claim$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_approve_claim(IN p_claim_id INT UNSIGNED)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_old_id INT UNSIGNED DEFAULT NULL; DECLARE v_old VARCHAR(32) DEFAULT NULL; DECLARE v_new INT UNSIGNED;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_approve_claim', 'VendorClaim',
   JSON_OBJECT('ClaimID',p_claim_id,'ReturnID',(SELECT ReturnID FROM VendorClaim WHERE ClaimID=p_claim_id),'LineNumber',(SELECT LineNumber FROM VendorClaim WHERE ClaimID=p_claim_id)),
   JSON_OBJECT(),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT c.ClaimStatusID, s.Code INTO v_old_id, v_old FROM VendorClaim c JOIN ReferenceValue s ON s.ReferenceValueID=c.ClaimStatusID WHERE c.ClaimID=p_claim_id FOR UPDATE;
 IF v_old IS NULL OR v_old<>'Submitted' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only submitted claims can be approved'; END IF;
 SELECT ReferenceValueID INTO v_new FROM ReferenceValue WHERE Domain='ClaimStatus' AND Code='Approved' AND IsActive=1;
 IF v_new IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active Approved status'; END IF;
 CALL sp_internal_validate_transition('VendorClaim', 'APPROVE_CLAIM', v_old_id, v_new, v_actor);
 UPDATE VendorClaim SET ClaimStatusID=v_new WHERE ClaimID=p_claim_id;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'CLAIM_APPROVED','VendorClaim',JSON_OBJECT('ClaimID',p_claim_id),JSON_OBJECT('Status','Submitted'),JSON_OBJECT('Status','Approved'),fn_audit_transaction_id());
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_settle_claim$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_settle_claim(IN p_claim_id INT UNSIGNED, IN p_amount DECIMAL(12,2))
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_old_id INT UNSIGNED DEFAULT NULL; DECLARE v_old VARCHAR(32) DEFAULT NULL; DECLARE v_new INT UNSIGNED;
 DECLARE v_requested DECIMAL(12,2) DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_settle_claim', 'VendorClaim',
   JSON_OBJECT('ClaimID',p_claim_id,'ReturnID',(SELECT ReturnID FROM VendorClaim WHERE ClaimID=p_claim_id),'LineNumber',(SELECT LineNumber FROM VendorClaim WHERE ClaimID=p_claim_id)),
   JSON_OBJECT('Amount',p_amount),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_amount IS NULL OR p_amount<=0 THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Settlement must be positive'; END IF;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT c.ClaimStatusID, s.Code, c.RequestedAmount INTO v_old_id, v_old, v_requested FROM VendorClaim c JOIN ReferenceValue s ON s.ReferenceValueID=c.ClaimStatusID WHERE c.ClaimID=p_claim_id FOR UPDATE;
 IF v_old IS NULL OR v_old<>'Approved' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only approved claims can settle'; END IF;
 IF p_amount > v_requested THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Settlement cannot exceed requested claim amount'; END IF;
 SELECT ReferenceValueID INTO v_new FROM ReferenceValue WHERE Domain='ClaimStatus' AND Code='Settled' AND IsActive=1;
 IF v_new IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active Settled status'; END IF;
 CALL sp_internal_validate_transition('VendorClaim', 'SETTLE_CLAIM', v_old_id, v_new, v_actor);
 UPDATE VendorClaim SET ClaimStatusID=v_new,SettlementAmount=p_amount,SettledAt=UTC_TIMESTAMP(6) WHERE ClaimID=p_claim_id;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'CLAIM_SETTLED','VendorClaim',JSON_OBJECT('ClaimID',p_claim_id),JSON_OBJECT('Status','Approved'),JSON_OBJECT('Status','Settled','Amount',p_amount),fn_audit_transaction_id());
 COMMIT;
 IF p_amount < v_requested THEN
  SIGNAL SQLSTATE '01000' SET MYSQL_ERRNO=51000, MESSAGE_TEXT='Settled below the requested amount (partial recovery)';
 END IF;
END$$

-- ---------------------------------------------------------------------------
-- FRD 5.2 exits: approval withdrawal, work-order cancellation, claim denial/cancellation.

DROP PROCEDURE IF EXISTS sp_internal_withdraw_approval$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_internal_withdraw_approval(
 IN p_actor INT UNSIGNED, IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED,
 IN p_order INT UNSIGNED, IN p_reason VARCHAR(500)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_status_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_status VARCHAR(32) DEFAULT NULL;
 DECLARE v_outcome VARCHAR(32) DEFAULT NULL;
 DECLARE v_order_state_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_order_state VARCHAR(32) DEFAULT NULL;
 DECLARE v_decision INT UNSIGNED DEFAULT NULL;
 DECLARE v_cancelled INT UNSIGNED DEFAULT NULL;
 DECLARE v_open_order INT UNSIGNED DEFAULT NULL;
 DECLARE v_open_order_status_id INT UNSIGNED DEFAULT NULL;

 IF p_reason IS NULL OR TRIM(p_reason) = '' THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='A reason is required';
 END IF;
 SELECT i.ItemStatusID, s.Code, o.Code INTO v_status_id, v_status, v_outcome FROM ReturnItem i
 JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 LEFT JOIN ReferenceValue o ON o.ReferenceValueID=i.ApprovedOutcomeID
 WHERE i.ReturnID=p_return_id AND i.LineNumber=p_line FOR UPDATE;
 IF v_status IS NULL THEN SIGNAL SQLSTATE '45004' SET MYSQL_ERRNO=50004, MESSAGE_TEXT='Item not found'; END IF;
 IF v_status NOT IN ('ApprovedForRepair','ApprovedForRestock','ApprovedForLiquidation','ApprovedForDisposal') THEN
  SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only an unstarted approval can be withdrawn';
 END IF;

 IF p_order IS NOT NULL THEN
  SELECT w.WorkOrderStatusID, s.Code INTO v_order_state_id, v_order_state FROM WorkOrder w JOIN ReferenceValue s ON s.ReferenceValueID=w.WorkOrderStatusID
  WHERE w.ReturnID=p_return_id AND w.LineNumber=p_line AND w.WorkOrderNumber=p_order FOR UPDATE;
  IF v_order_state IS NULL THEN SIGNAL SQLSTATE '45004' SET MYSQL_ERRNO=50004, MESSAGE_TEXT='Work order not found'; END IF;
  IF v_order_state <> 'Open' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only an Open (unstarted) work order can be cancelled'; END IF;
 END IF;

 SELECT ReferenceValueID INTO v_decision FROM ReferenceValue WHERE Domain='ItemStatus' AND Code='AwaitingDecision' AND IsActive=1;
 SELECT ReferenceValueID INTO v_cancelled FROM ReferenceValue WHERE Domain='WorkOrderStatus' AND Code='Cancelled' AND IsActive=1;
 IF v_decision IS NULL OR v_cancelled IS NULL THEN
  SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active AwaitingDecision/Cancelled status';
 END IF;

 CALL sp_internal_validate_transition('ReturnItem', 'WITHDRAW_APPROVAL', v_status_id, v_decision, p_actor);

 -- An approved repair can have at most one Open order (sp_assign_repair enforces it).
 SELECT w.WorkOrderNumber, w.WorkOrderStatusID INTO v_open_order, v_open_order_status_id
 FROM WorkOrder w JOIN ReferenceValue s ON s.ReferenceValueID=w.WorkOrderStatusID
 WHERE w.ReturnID=p_return_id AND w.LineNumber=p_line AND s.Code='Open' LIMIT 1 FOR UPDATE;
 IF v_open_order IS NOT NULL THEN
  CALL sp_internal_validate_transition('WorkOrder', 'CANCEL_WORK_ORDER', v_open_order_status_id, v_cancelled, p_actor);
  UPDATE WorkOrder SET WorkOrderStatusID=v_cancelled
  WHERE ReturnID=p_return_id AND LineNumber=p_line AND WorkOrderNumber=v_open_order;
  INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
  VALUES(p_actor,UTC_TIMESTAMP(6),'REPAIR_CANCELLED','WorkOrder',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',v_open_order),
   JSON_OBJECT('Status','Open'),JSON_OBJECT('Status','Cancelled','Reason',p_reason),fn_audit_transaction_id());
 END IF;

 SET @wr_cancelled_order = v_open_order;
 UPDATE ReturnItem SET ItemStatusID=v_decision, ApprovedOutcomeID=NULL, ApprovedByUserID=NULL, ApprovedAt=NULL,
  RestockEstimatedValue=NULL, LiquidationProceeds=NULL, DisposalCost=NULL
 WHERE ReturnID=p_return_id AND LineNumber=p_line;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(p_actor,UTC_TIMESTAMP(6),'APPROVAL_WITHDRAWN','ReturnItem',
  JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
  JSON_OBJECT('ItemStatus',v_status,'Outcome',v_outcome),
  JSON_OBJECT('ItemStatus','AwaitingDecision','Reason',p_reason,'CancelledWorkOrder',v_open_order),
  fn_audit_transaction_id());
END$$

DROP PROCEDURE IF EXISTS sp_withdraw_approval$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_withdraw_approval(
 IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED, IN p_reason VARCHAR(500)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_withdraw_approval', 'ReturnItem',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line),
   JSON_OBJECT('Reason',p_reason),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 START TRANSACTION;
 CALL sp_internal_resolve_actor('Manager', v_actor);
 CALL sp_internal_withdraw_approval(v_actor, p_return_id, p_line, NULL, p_reason);
 COMMIT;
 IF @wr_cancelled_order IS NOT NULL THEN
  SET @wr_msg = CONCAT('Open work order ', @wr_cancelled_order, ' was cancelled with the approval');
  SIGNAL SQLSTATE '01000' SET MYSQL_ERRNO=51000, MESSAGE_TEXT=@wr_msg;
 END IF;
END$$

DROP PROCEDURE IF EXISTS sp_cancel_work_order$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_cancel_work_order(
 IN p_return_id INT UNSIGNED, IN p_line SMALLINT UNSIGNED, IN p_order INT UNSIGNED, IN p_reason VARCHAR(500)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_cancel_work_order', 'WorkOrder',
   JSON_OBJECT('ReturnID',p_return_id,'LineNumber',p_line,'WorkOrderNumber',p_order),
   JSON_OBJECT('Reason',p_reason),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_order IS NULL THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Work order number is required'; END IF;
 START TRANSACTION;
 CALL sp_internal_resolve_actor('Manager', v_actor);
 CALL sp_internal_withdraw_approval(v_actor, p_return_id, p_line, p_order, p_reason);
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_deny_claim$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_deny_claim(IN p_claim_id INT UNSIGNED, IN p_reason VARCHAR(500))
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_old_id INT UNSIGNED DEFAULT NULL; DECLARE v_old VARCHAR(32) DEFAULT NULL; DECLARE v_new INT UNSIGNED DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_deny_claim', 'VendorClaim',
   JSON_OBJECT('ClaimID',p_claim_id,'ReturnID',(SELECT ReturnID FROM VendorClaim WHERE ClaimID=p_claim_id),'LineNumber',(SELECT LineNumber FROM VendorClaim WHERE ClaimID=p_claim_id)),
   JSON_OBJECT('Reason',p_reason),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_reason IS NULL OR TRIM(p_reason) = '' THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='A reason is required'; END IF;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT c.ClaimStatusID, s.Code INTO v_old_id, v_old FROM VendorClaim c JOIN ReferenceValue s ON s.ReferenceValueID=c.ClaimStatusID WHERE c.ClaimID=p_claim_id FOR UPDATE;
 IF v_old IS NULL OR v_old<>'Submitted' THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only submitted claims can be denied'; END IF;
 SELECT ReferenceValueID INTO v_new FROM ReferenceValue WHERE Domain='ClaimStatus' AND Code='Denied' AND IsActive=1;
 IF v_new IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active Denied status'; END IF;
 CALL sp_internal_validate_transition('VendorClaim', 'DENY_CLAIM', v_old_id, v_new, v_actor);
 UPDATE VendorClaim SET ClaimStatusID=v_new WHERE ClaimID=p_claim_id;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'CLAIM_DENIED','VendorClaim',JSON_OBJECT('ClaimID',p_claim_id),
  JSON_OBJECT('Status',v_old),JSON_OBJECT('Status','Denied','Reason',p_reason),fn_audit_transaction_id());
 COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_cancel_claim$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_cancel_claim(IN p_claim_id INT UNSIGNED, IN p_reason VARCHAR(500))
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL; DECLARE v_old_id INT UNSIGNED DEFAULT NULL; DECLARE v_old VARCHAR(32) DEFAULT NULL; DECLARE v_new INT UNSIGNED DEFAULT NULL;
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_cancel_claim', 'VendorClaim',
   JSON_OBJECT('ClaimID',p_claim_id,'ReturnID',(SELECT ReturnID FROM VendorClaim WHERE ClaimID=p_claim_id),'LineNumber',(SELECT LineNumber FROM VendorClaim WHERE ClaimID=p_claim_id)),
   JSON_OBJECT('Reason',p_reason),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;
 IF p_reason IS NULL OR TRIM(p_reason) = '' THEN SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='A reason is required'; END IF;
 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT c.ClaimStatusID, s.Code INTO v_old_id, v_old FROM VendorClaim c JOIN ReferenceValue s ON s.ReferenceValueID=c.ClaimStatusID WHERE c.ClaimID=p_claim_id FOR UPDATE;
 IF v_old IS NULL OR v_old NOT IN ('Submitted','Approved') THEN SIGNAL SQLSTATE '45009' SET MYSQL_ERRNO=50009, MESSAGE_TEXT='Only submitted or approved claims can be cancelled'; END IF;
 SELECT ReferenceValueID INTO v_new FROM ReferenceValue WHERE Domain='ClaimStatus' AND Code='Cancelled' AND IsActive=1;
 IF v_new IS NULL THEN SIGNAL SQLSTATE '45500' SET MYSQL_ERRNO=50500, MESSAGE_TEXT='Missing active Cancelled status'; END IF;
 CALL sp_internal_validate_transition('VendorClaim', 'CANCEL_CLAIM', v_old_id, v_new, v_actor);
 UPDATE VendorClaim SET ClaimStatusID=v_new WHERE ClaimID=p_claim_id;
 INSERT INTO AuditLog(UserID,RecordedAt,Action,EntityName,RecordKey,OldValues,NewValues,TransactionID)
 VALUES(v_actor,UTC_TIMESTAMP(6),'CLAIM_CANCELLED','VendorClaim',JSON_OBJECT('ClaimID',p_claim_id),
  JSON_OBJECT('Status',v_old),JSON_OBJECT('Status','Cancelled','Reason',p_reason),fn_audit_transaction_id());
 COMMIT;
END$$

-- ---------------------------------------------------------------------------
-- Monthly Sales Entry

DROP PROCEDURE IF EXISTS sp_enter_monthly_sales$$
CREATE DEFINER='wr_owner'@'localhost' PROCEDURE sp_enter_monthly_sales(
 IN p_sku VARCHAR(64),
 IN p_month DATE,
 IN p_units_sold INT UNSIGNED,
 IN p_source_ref VARCHAR(150)
)
SQL SECURITY DEFINER
BEGIN
 DECLARE v_actor INT UNSIGNED DEFAULT NULL;
 DECLARE v_product_id INT UNSIGNED DEFAULT NULL;
 DECLARE v_tx VARCHAR(64);
 DECLARE v_err_state CHAR(5) DEFAULT NULL;
 DECLARE v_err_no INT DEFAULT NULL;
 DECLARE v_err_msg TEXT DEFAULT NULL;
 DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN
  GET DIAGNOSTICS CONDITION 1 v_err_state = RETURNED_SQLSTATE, v_err_no = MYSQL_ERRNO, v_err_msg = MESSAGE_TEXT;
  ROLLBACK;
  CALL sp_internal_log_rejection('sp_enter_monthly_sales', 'SalesSummary',
   JSON_OBJECT('SKU',p_sku,'CalendarMonth',CAST(p_month AS CHAR)),
   JSON_OBJECT('UnitsSold',p_units_sold,'SourceReference',p_source_ref),
   v_err_state, v_err_no, v_err_msg);
  RESIGNAL;
 END;

 IF p_month IS NULL OR DAYOFMONTH(p_month) <> 1 THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Calendar month must be first day of month (YYYY-MM-01)';
 END IF;
 IF p_units_sold IS NULL THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Units sold is required';
 END IF;

 START TRANSACTION;

 CALL sp_internal_resolve_actor('Manager', v_actor);

 SELECT ProductID INTO v_product_id FROM Product
 WHERE SKU=p_sku AND IsActive=1 LIMIT 1;
 IF v_product_id IS NULL THEN
  SIGNAL SQLSTATE '45001' SET MYSQL_ERRNO=50001, MESSAGE_TEXT='Invalid or inactive product SKU';
 END IF;

 INSERT INTO SalesSummary (ProductID, CalendarMonth, UnitsSold, SourceReference, EnteredByUserID, UpdatedAt)
 VALUES (v_product_id, p_month, p_units_sold, p_source_ref, v_actor, UTC_TIMESTAMP(6))
 ON DUPLICATE KEY UPDATE
   UnitsSold=VALUES(UnitsSold),
   SourceReference=VALUES(SourceReference),
   EnteredByUserID=VALUES(EnteredByUserID),
   UpdatedAt=VALUES(UpdatedAt);

 SET v_tx = fn_audit_transaction_id();
 INSERT INTO AuditLog(UserID, RecordedAt, Action, EntityName, RecordKey, OldValues, NewValues, TransactionID)
 VALUES (v_actor, UTC_TIMESTAMP(6), 'SALES_ENTERED', 'SalesSummary',
  JSON_OBJECT('ProductID', v_product_id, 'CalendarMonth', CAST(p_month AS CHAR)), NULL,
  JSON_OBJECT('UnitsSold', p_units_sold, 'SourceReference', p_source_ref), v_tx);

 COMMIT;
END$$
DELIMITER ;
