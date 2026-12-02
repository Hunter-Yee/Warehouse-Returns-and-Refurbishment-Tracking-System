-- Warehouse Returns: audit & two-identity helper functions (MySQL 8.0.16+).
-- Financial recovery is still calculated only in vw_item_recovery; no function duplicates it.
-- These functions answer "which human", "through which system", "via which channel", and
-- "which transaction" for the history (temporal) tables, AuditLog, and stored procedures.
-- Run before 030_procedures.sql and 050_history_triggers.sql.
DELIMITER $$

-- The actual MySQL connection account ('wr_app_service', 'wr_manager01', 'root', ...).
-- USER() is the connecting client even inside DEFINER procedures and triggers.
DROP FUNCTION IF EXISTS fn_audit_system_login$$
CREATE DEFINER='wr_owner'@'localhost' FUNCTION fn_audit_system_login() RETURNS VARCHAR(100)
NOT DETERMINISTIC NO SQL SQL SECURITY INVOKER
BEGIN
 RETURN SUBSTRING_INDEX(USER(), '@', 1);
END$$

-- The effective acting human login ('wr_manager01', 'root', ...).
-- When connected via the trusted application service account ('wr_app_service'), resolves
-- the on-behalf-of identity from @wr_on_behalf_of (set by sp_set_app_context).
-- Direct staff connections CANNOT spoof @wr_on_behalf_of: it is ignored for all other logins.
DROP FUNCTION IF EXISTS fn_audit_login$$
CREATE DEFINER='wr_owner'@'localhost' FUNCTION fn_audit_login() RETURNS VARCHAR(100)
NOT DETERMINISTIC NO SQL SQL SECURITY INVOKER
BEGIN
 DECLARE v_sys VARCHAR(100);
 SET v_sys = SUBSTRING_INDEX(USER(), '@', 1);
 IF v_sys = 'wr_app_service' THEN
  RETURN NULLIF(TRIM(@wr_on_behalf_of), '');
 END IF;
 RETURN v_sys;
END$$

-- The change channel ('UI', 'API', 'BATCH', or 'DIRECT_SQL').
DROP FUNCTION IF EXISTS fn_audit_source$$
CREATE DEFINER='wr_owner'@'localhost' FUNCTION fn_audit_source() RETURNS VARCHAR(24)
NOT DETERMINISTIC NO SQL SQL SECURITY INVOKER
BEGIN
 IF SUBSTRING_INDEX(USER(), '@', 1) = 'wr_app_service' THEN
  RETURN COALESCE(NULLIF(TRIM(@wr_change_source), ''), 'API');
 END IF;
 RETURN 'DIRECT_SQL';
END$$

-- The AppUser behind the effective acting login, or NULL for setup/unauthenticated accounts.
DROP FUNCTION IF EXISTS fn_audit_user_id$$
CREATE DEFINER='wr_owner'@'localhost' FUNCTION fn_audit_user_id() RETURNS INT UNSIGNED
NOT DETERMINISTIC READS SQL DATA SQL SECURITY DEFINER
BEGIN
 RETURN (SELECT UserID FROM AppUser WHERE LoginIdentifier = fn_audit_login() LIMIT 1);
END$$

-- One ID per database transaction, shared by every history and AuditLog row the transaction
-- writes: '<connection id>-<transaction event id>' from Performance Schema, which identifies
-- the current transaction (each autocommit statement is its own transaction). It is unique
-- for the life of the server process; pair it with the row timestamps across restarts.
-- Falls back to a per-call UUID if transaction instrumentation is disabled.
DROP FUNCTION IF EXISTS fn_audit_transaction_id$$
CREATE DEFINER='wr_owner'@'localhost' FUNCTION fn_audit_transaction_id() RETURNS VARCHAR(64)
NOT DETERMINISTIC READS SQL DATA SQL SECURITY DEFINER
BEGIN
 DECLARE v_id VARCHAR(64) DEFAULT NULL;
 SELECT CONCAT(CONNECTION_ID(), '-', EVENT_ID) INTO v_id
 FROM performance_schema.events_transactions_current
 WHERE THREAD_ID = PS_CURRENT_THREAD_ID() AND STATE = 'ACTIVE'
 LIMIT 1;
 RETURN COALESCE(v_id, UUID());
END$$

DELIMITER ;

SELECT ROUTINE_NAME FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = DATABASE() AND ROUTINE_TYPE = 'FUNCTION' ORDER BY ROUTINE_NAME;
