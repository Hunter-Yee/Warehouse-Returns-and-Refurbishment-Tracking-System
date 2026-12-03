-- Verify required objects are present. Query results are evidence; inspect expected counts.
-- 1. Base tables verification (expected: 18 base tables + 17 history tables + 2 SchemaBuild tables)
SELECT COUNT(*) AS BaseTableCount FROM information_schema.TABLES
 WHERE TABLE_SCHEMA=DATABASE() AND TABLE_TYPE='BASE TABLE' AND TABLE_NAME NOT LIKE '%History' AND TABLE_NAME NOT LIKE 'SchemaBuild%';
SELECT COUNT(*) AS HistoryTableCount FROM information_schema.TABLES
 WHERE TABLE_SCHEMA=DATABASE() AND TABLE_TYPE='BASE TABLE' AND TABLE_NAME LIKE '%History';
SELECT TABLE_NAME FROM information_schema.TABLES
 WHERE TABLE_SCHEMA=DATABASE() AND TABLE_TYPE='BASE TABLE' ORDER BY TABLE_NAME;

-- 2. Views verification (expected: 6 views: 4 reporting + 2 audit trail)
SELECT COUNT(*) AS ViewCount FROM information_schema.VIEWS
 WHERE TABLE_SCHEMA=DATABASE();
SELECT TABLE_NAME AS ViewName FROM information_schema.VIEWS
 WHERE TABLE_SCHEMA=DATABASE() ORDER BY TABLE_NAME;

-- 3. Constraints and Indexes
SELECT TABLE_NAME,CONSTRAINT_NAME,CONSTRAINT_TYPE
 FROM information_schema.TABLE_CONSTRAINTS WHERE TABLE_SCHEMA=DATABASE()
 ORDER BY TABLE_NAME,CONSTRAINT_TYPE,CONSTRAINT_NAME;
SELECT TABLE_NAME,INDEX_NAME,COLUMN_NAME,SEQ_IN_INDEX
 FROM information_schema.STATISTICS WHERE TABLE_SCHEMA=DATABASE()
 ORDER BY TABLE_NAME,INDEX_NAME,SEQ_IN_INDEX;

-- 4. Routines (Stored Procedures) verification
SELECT ROUTINE_NAME,ROUTINE_TYPE FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA=DATABASE() ORDER BY ROUTINE_NAME;

-- Phase 3 Procedures (sp_register_return, sp_record_initial_inspection, sp_approve_disposition)
SELECT ROUTINE_NAME,ROUTINE_TYPE FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_NAME IN
 ('sp_register_return','sp_register_single_return','sp_record_initial_inspection','sp_approve_disposition') ORDER BY ROUTINE_NAME;

-- Midterm-feedback procedures (FRD 5.2 exits), audit trail, and Final Project metadata/app API
SELECT ROUTINE_NAME, ROUTINE_TYPE FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_NAME IN
 ('sp_withdraw_approval','sp_cancel_work_order','sp_deny_claim','sp_cancel_claim','sp_get_item_audit_trail',
  'sp_set_app_context','sp_clear_app_context','sp_internal_resolve_actor','sp_internal_validate_transition',
  'sp_get_indicator_metadata','sp_get_workflow_metadata','sp_get_operational_dashboard','sp_get_open_items_page',
  'sp_get_item_as_of_snapshot','sp_get_master_audit_trail')
 ORDER BY ROUTINE_NAME;

-- Every routine, trigger and view must be owned by the locked wr_owner account (expected: 0 rows)
SELECT 'ROUTINE' AS ObjectType, ROUTINE_NAME AS ObjectName, DEFINER FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA=DATABASE() AND DEFINER <> 'wr_owner@localhost'
UNION ALL SELECT 'TRIGGER', TRIGGER_NAME, DEFINER FROM information_schema.TRIGGERS
 WHERE TRIGGER_SCHEMA=DATABASE() AND DEFINER <> 'wr_owner@localhost'
UNION ALL SELECT 'VIEW', TABLE_NAME, DEFINER FROM information_schema.VIEWS
 WHERE TABLE_SCHEMA=DATABASE() AND DEFINER <> 'wr_owner@localhost';

-- Phase 4 Procedures
SELECT ROUTINE_NAME, ROUTINE_TYPE FROM information_schema.ROUTINES
 WHERE ROUTINE_SCHEMA=DATABASE() AND ROUTINE_NAME IN
 ('sp_assign_repair','sp_start_repair','sp_complete_repair','sp_record_postrepair_inspection',
  'sp_record_final_inspection','sp_move_item','sp_submit_claim','sp_approve_claim',
  'sp_settle_claim','sp_enter_monthly_sales') ORDER BY ROUTINE_NAME;

-- 5. Triggers verification
SELECT TRIGGER_NAME,EVENT_OBJECT_TABLE,EVENT_MANIPULATION,ACTION_TIMING FROM information_schema.TRIGGERS
 WHERE TRIGGER_SCHEMA=DATABASE() ORDER BY TRIGGER_NAME;
SELECT TRIGGER_NAME,EVENT_MANIPULATION,ACTION_TIMING FROM information_schema.TRIGGERS
 WHERE TRIGGER_SCHEMA=DATABASE() AND TRIGGER_NAME IN
 ('trg_movement_before_insert','trg_movement_after_insert',
  'trg_returnitem_workflow_bu','trg_workorder_workflow_bu','trg_vendorclaim_workflow_bu',
  'trg_auditlog_before_insert','trg_auditlog_before_update','trg_auditlog_before_delete') ORDER BY TRIGGER_NAME;

-- 6. Operational row metrics
SELECT 'Repair order rows' AS metric,COUNT(*) AS total FROM WorkOrder
UNION ALL SELECT 'Vendor claim rows',COUNT(*) FROM VendorClaim
UNION ALL SELECT 'Movement rows',COUNT(*) FROM InventoryMovement;

-- 7. Workflow check: return items and inspection counts
SELECT i.ReturnID,i.LineNumber,s.Code AS ItemStatus,COUNT(ins.InspectionID) AS Inspections
 FROM ReturnItem i JOIN ReferenceValue s ON s.ReferenceValueID=i.ItemStatusID
 LEFT JOIN Inspection ins ON ins.ReturnID=i.ReturnID AND ins.LineNumber=i.LineNumber
 GROUP BY i.ReturnID,i.LineNumber,s.Code ORDER BY i.ReturnID,i.LineNumber;
