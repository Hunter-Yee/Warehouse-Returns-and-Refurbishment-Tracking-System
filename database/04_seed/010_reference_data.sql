-- Run once on a fresh schema, before 020_sample_data.sql.

INSERT INTO Role (RoleCode, Description) VALUES
 ('Receiving', 'Receive returns and move items'),
 ('Inspector', 'Record item inspections'),
 ('Technician', 'Work on assigned repair orders'),
 ('Manager', 'Approve outcomes and manage claims and reports'),
 ('Administrator', 'Manage users, roles, locations and reference values');

INSERT INTO ReferenceValue (Domain, Code, Description, DisplayOrder) VALUES
 ('ReturnReason', 'Damaged', 'Product arrived damaged', 1),
 ('ReturnReason', 'Defective', 'Product is not functioning', 2),
 ('ReturnReason', 'WrongItem', 'Wrong item received', 3),
 ('ReturnReason', 'Unwanted', 'Customer no longer wants item', 4),
 ('ReturnReason', 'Other', 'Other return reason', 5),
 ('ConditionGrade', 'A', 'Like new', 1),
 ('ConditionGrade', 'B', 'Usable with wear', 2),
 ('ConditionGrade', 'C', 'Needs repair', 3),
 ('ConditionGrade', 'D', 'Beyond repair', 4),
 ('ItemStatus', 'AwaitingInspection', 'Awaiting initial inspection', 1),
 ('ItemStatus', 'AwaitingDecision', 'Awaiting manager decision', 2),
 ('ItemStatus', 'ApprovedForRepair', 'Repair approved', 3),
 ('ItemStatus', 'InRepair', 'Repair in progress', 4),
 ('ItemStatus', 'AwaitingFinalInspection', 'Awaiting post-repair inspection', 5),
 ('ItemStatus', 'ApprovedForRestock', 'Restock approved', 6),
 ('ItemStatus', 'ApprovedForLiquidation', 'Liquidation approved', 7),
 ('ItemStatus', 'ApprovedForDisposal', 'Disposal approved', 8),
 ('ItemStatus', 'Restocked', 'Restocked and completed', 9),
 ('ItemStatus', 'Liquidated', 'Liquidated and completed', 10),
 ('ItemStatus', 'Disposed', 'Disposed and completed', 11),
 ('WorkOrderStatus', 'Open', 'Assigned but not started', 1),
 ('WorkOrderStatus', 'InProgress', 'Repair in progress', 2),
 ('WorkOrderStatus', 'Completed', 'Repair work completed', 3),
 ('WorkOrderStatus', 'Cancelled', 'Repair cancelled before start', 4),
 ('ClaimStatus', 'Submitted', 'Claim submitted', 1),
 ('ClaimStatus', 'Approved', 'Claim approved', 2),
 ('ClaimStatus', 'Settled', 'Settlement received', 3),
 ('ClaimStatus', 'Denied', 'Claim denied', 4),
 ('ClaimStatus', 'Cancelled', 'Claim cancelled', 5),
 ('InspectionType', 'Initial', 'Initial intake inspection', 1),
 ('InspectionType', 'PostRepair', 'Inspection after repair completion', 2),
 ('InspectionType', 'Final', 'Optional final inspection', 3),
 ('InspectionResult', 'Pass', 'Inspection passed', 1),
 ('InspectionResult', 'Fail', 'Inspection failed', 2),
 ('InspectionResult', 'Inconclusive', 'Further inspection required', 3),
 ('Disposition', 'Repair', 'Repair item', 1),
 ('Disposition', 'Restock', 'Return to saleable stock', 2),
 ('Disposition', 'Liquidate', 'Sell through liquidation', 3),
 ('Disposition', 'Dispose', 'Dispose of item', 4),
 ('LocationType', 'Intake', 'Return intake area', 1),
 ('LocationType', 'Inspection', 'Inspection work area', 2),
 ('LocationType', 'Repair', 'Repair work area', 3),
 ('LocationType', 'Storage', 'Warehouse storage', 4),
 ('LocationType', 'SaleableStock', 'Saleable inventory', 5),
 ('LocationType', 'LiquidationExit', 'Liquidation dispatch', 6),
 ('LocationType', 'DisposalExit', 'Disposal dispatch', 7),
 ('MovementType', 'Relocate', 'Move between operational locations', 1),
 ('MovementType', 'Restock', 'Final restock movement', 2),
 ('MovementType', 'Liquidate', 'Final liquidation movement', 3),
 ('MovementType', 'Dispose', 'Final disposal movement', 4),
 ('Region', 'Northeast', 'Northeast sales region', 1),
 ('Region', 'Southeast', 'Southeast sales region', 2),
 ('Region', 'Midwest', 'Midwest sales region', 3),
 ('Region', 'Southwest', 'Southwest sales region', 4),
 ('Region', 'West', 'West sales region', 5);

-- ---------------------------------------------------------------------------
-- Seed WorkflowTransition metadata (39 transitions: 29 ReturnItem, 4 WorkOrder, 6 VendorClaim)
INSERT INTO WorkflowTransition
 (EntityName, ActionCode, ActionLabel, FromStatusID, ToStatusID, RequiredRoleID, ProcedureName, DisplayOrder)
SELECT x.EntityName, x.ActionCode, x.ActionLabel, fs.ReferenceValueID, ts.ReferenceValueID, r.RoleID, x.ProcedureName, x.DisplayOrder
FROM (
 SELECT 'ReturnItem' AS EntityName, 'REGISTER_RETURN' AS ActionCode, 'Register Return Intake' AS ActionLabel,
        NULL AS FromDomain, NULL AS FromCode, 'ItemStatus' AS ToDomain, 'AwaitingInspection' AS ToCode,
        'Receiving' AS RoleCode, 'sp_register_return' AS ProcedureName, 1 AS DisplayOrder
 UNION ALL SELECT 'ReturnItem', 'INITIAL_INSPECT_CONCLUSIVE', 'Record Initial Inspection (Pass/Fail)',
        'ItemStatus', 'AwaitingInspection', 'ItemStatus', 'AwaitingDecision', 'Inspector', 'sp_record_initial_inspection', 10
 UNION ALL SELECT 'ReturnItem', 'INITIAL_INSPECT_INCONCLUSIVE', 'Record Initial Inspection (Inconclusive)',
        'ItemStatus', 'AwaitingInspection', 'ItemStatus', 'AwaitingInspection', 'Inspector', 'sp_record_initial_inspection', 11
 UNION ALL SELECT 'ReturnItem', 'APPROVE_REPAIR', 'Approve for Repair',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'ApprovedForRepair', 'Manager', 'sp_approve_disposition', 20
 UNION ALL SELECT 'ReturnItem', 'APPROVE_RESTOCK', 'Approve for Restock',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'ApprovedForRestock', 'Manager', 'sp_approve_disposition', 21
 UNION ALL SELECT 'ReturnItem', 'APPROVE_LIQUIDATE', 'Approve for Liquidation',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'ApprovedForLiquidation', 'Manager', 'sp_approve_disposition', 22
 UNION ALL SELECT 'ReturnItem', 'APPROVE_DISPOSE', 'Approve for Disposal',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'ApprovedForDisposal', 'Manager', 'sp_approve_disposition', 23
 UNION ALL SELECT 'ReturnItem', 'WITHDRAW_APPROVAL', 'Withdraw Approval',
        'ItemStatus', 'ApprovedForRepair', 'ItemStatus', 'AwaitingDecision', 'Manager', 'sp_withdraw_approval', 30
 UNION ALL SELECT 'ReturnItem', 'WITHDRAW_APPROVAL', 'Withdraw Approval',
        'ItemStatus', 'ApprovedForRestock', 'ItemStatus', 'AwaitingDecision', 'Manager', 'sp_withdraw_approval', 31
 UNION ALL SELECT 'ReturnItem', 'WITHDRAW_APPROVAL', 'Withdraw Approval',
        'ItemStatus', 'ApprovedForLiquidation', 'ItemStatus', 'AwaitingDecision', 'Manager', 'sp_withdraw_approval', 32
 UNION ALL SELECT 'ReturnItem', 'WITHDRAW_APPROVAL', 'Withdraw Approval',
        'ItemStatus', 'ApprovedForDisposal', 'ItemStatus', 'AwaitingDecision', 'Manager', 'sp_withdraw_approval', 33
 UNION ALL SELECT 'ReturnItem', 'START_REPAIR', 'Start Repair',
        'ItemStatus', 'ApprovedForRepair', 'ItemStatus', 'InRepair', 'Technician', 'sp_start_repair', 40
 UNION ALL SELECT 'ReturnItem', 'COMPLETE_REPAIR', 'Complete Repair',
        'ItemStatus', 'InRepair', 'ItemStatus', 'AwaitingFinalInspection', 'Technician', 'sp_complete_repair', 41
 UNION ALL SELECT 'ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', 'Record Post-Repair Inspection (Pass/Fail)',
        'ItemStatus', 'AwaitingFinalInspection', 'ItemStatus', 'AwaitingDecision', 'Inspector', 'sp_record_postrepair_inspection', 50
 UNION ALL SELECT 'ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', 'Record Post-Repair Inspection (Inconclusive)',
        'ItemStatus', 'AwaitingFinalInspection', 'ItemStatus', 'AwaitingFinalInspection', 'Inspector', 'sp_record_postrepair_inspection', 51
 UNION ALL SELECT 'ReturnItem', 'FINAL_INSPECT_REPAIRED', 'Record Final Inspection (Pass/Fail)',
        'ItemStatus', 'AwaitingFinalInspection', 'ItemStatus', 'AwaitingDecision', 'Inspector', 'sp_record_final_inspection', 52
 UNION ALL SELECT 'ReturnItem', 'FINAL_INSPECT_INCONCLUSIVE', 'Record Final Inspection (Inconclusive)',
        'ItemStatus', 'AwaitingFinalInspection', 'ItemStatus', 'AwaitingFinalInspection', 'Inspector', 'sp_record_final_inspection', 53
 UNION ALL SELECT 'ReturnItem', 'FINAL_INSPECT_RECHECK', 'Record Final Re-check Inspection',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'AwaitingDecision', 'Inspector', 'sp_record_final_inspection', 54
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'AwaitingInspection', 'ItemStatus', 'AwaitingInspection', 'Receiving', 'sp_move_item', 60
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'AwaitingDecision', 'ItemStatus', 'AwaitingDecision', 'Receiving', 'sp_move_item', 61
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'ApprovedForRepair', 'ItemStatus', 'ApprovedForRepair', 'Receiving', 'sp_move_item', 62
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'InRepair', 'ItemStatus', 'InRepair', 'Receiving', 'sp_move_item', 63
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'AwaitingFinalInspection', 'ItemStatus', 'AwaitingFinalInspection', 'Receiving', 'sp_move_item', 64
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'ApprovedForRestock', 'ItemStatus', 'ApprovedForRestock', 'Receiving', 'sp_move_item', 65
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'ApprovedForLiquidation', 'ItemStatus', 'ApprovedForLiquidation', 'Receiving', 'sp_move_item', 66
 UNION ALL SELECT 'ReturnItem', 'MOVE_RELOCATE', 'Relocate Item',
        'ItemStatus', 'ApprovedForDisposal', 'ItemStatus', 'ApprovedForDisposal', 'Receiving', 'sp_move_item', 67
 UNION ALL SELECT 'ReturnItem', 'MOVE_RESTOCK', 'Complete Restock Move',
        'ItemStatus', 'ApprovedForRestock', 'ItemStatus', 'Restocked', 'Receiving', 'sp_move_item', 70
 UNION ALL SELECT 'ReturnItem', 'MOVE_LIQUIDATE', 'Complete Liquidation Move',
        'ItemStatus', 'ApprovedForLiquidation', 'ItemStatus', 'Liquidated', 'Receiving', 'sp_move_item', 71
 UNION ALL SELECT 'ReturnItem', 'MOVE_DISPOSE', 'Complete Disposal Move',
        'ItemStatus', 'ApprovedForDisposal', 'ItemStatus', 'Disposed', 'Receiving', 'sp_move_item', 72
 -- WorkOrder transitions
 UNION ALL SELECT 'WorkOrder', 'ASSIGN_REPAIR', 'Assign Repair Order',
        NULL, NULL, 'WorkOrderStatus', 'Open', 'Manager', 'sp_assign_repair', 1
 UNION ALL SELECT 'WorkOrder', 'START_REPAIR', 'Start Assigned Repair',
        'WorkOrderStatus', 'Open', 'WorkOrderStatus', 'InProgress', 'Technician', 'sp_start_repair', 2
 UNION ALL SELECT 'WorkOrder', 'COMPLETE_REPAIR', 'Complete Repair Order',
        'WorkOrderStatus', 'InProgress', 'WorkOrderStatus', 'Completed', 'Technician', 'sp_complete_repair', 3
 UNION ALL SELECT 'WorkOrder', 'CANCEL_WORK_ORDER', 'Cancel Work Order',
        'WorkOrderStatus', 'Open', 'WorkOrderStatus', 'Cancelled', 'Manager', 'sp_cancel_work_order', 4
 -- VendorClaim transitions
 UNION ALL SELECT 'VendorClaim', 'SUBMIT_CLAIM', 'Submit Vendor Claim',
        NULL, NULL, 'ClaimStatus', 'Submitted', 'Manager', 'sp_submit_claim', 1
 UNION ALL SELECT 'VendorClaim', 'APPROVE_CLAIM', 'Approve Vendor Claim',
        'ClaimStatus', 'Submitted', 'ClaimStatus', 'Approved', 'Manager', 'sp_approve_claim', 2
 UNION ALL SELECT 'VendorClaim', 'SETTLE_CLAIM', 'Settle Vendor Claim',
        'ClaimStatus', 'Approved', 'ClaimStatus', 'Settled', 'Manager', 'sp_settle_claim', 3
 UNION ALL SELECT 'VendorClaim', 'DENY_CLAIM', 'Deny Vendor Claim',
        'ClaimStatus', 'Submitted', 'ClaimStatus', 'Denied', 'Manager', 'sp_deny_claim', 4
 UNION ALL SELECT 'VendorClaim', 'CANCEL_CLAIM', 'Cancel Vendor Claim',
        'ClaimStatus', 'Submitted', 'ClaimStatus', 'Cancelled', 'Manager', 'sp_cancel_claim', 5
 UNION ALL SELECT 'VendorClaim', 'CANCEL_CLAIM', 'Cancel Vendor Claim',
        'ClaimStatus', 'Approved', 'ClaimStatus', 'Cancelled', 'Manager', 'sp_cancel_claim', 6
) x
LEFT JOIN ReferenceValue fs ON fs.Domain = x.FromDomain AND fs.Code = x.FromCode
JOIN ReferenceValue ts ON ts.Domain = x.ToDomain AND ts.Code = x.ToCode
JOIN Role r ON r.RoleCode = x.RoleCode;

-- ---------------------------------------------------------------------------
-- Seed WorkflowActionField metadata (dynamic screen fields & validation rules)
INSERT INTO WorkflowActionField
 (EntityName, ActionCode, FieldName, FieldLabel, FieldType, IndicatorDomain, FilterCode, DefaultValue, IsRequired, MinValue, MaxLength, DisplayOrder, HelpText)
VALUES
 ('ReturnItem', 'REGISTER_RETURN', 'external_ref', 'External Return Reference', 'text', NULL, NULL, NULL, 1, NULL, 100, 1, 'Unique RMA or carrier reference'),
 ('ReturnItem', 'REGISTER_RETURN', 'region', 'Origin Region', 'indicator', 'Region', NULL, NULL, 1, NULL, NULL, 2, 'Sales region the return came from (feeds warehouse region reporting)'),
 ('ReturnItem', 'REGISTER_RETURN', 'sku', 'Product SKU', 'product', NULL, 'ACTIVE', NULL, 1, NULL, 64, 2, 'Active product SKU'),
 ('ReturnItem', 'REGISTER_RETURN', 'serial', 'Serial Number', 'text', NULL, NULL, NULL, 0, NULL, 100, 3, 'Required when product is serial-tracked'),
 ('ReturnItem', 'REGISTER_RETURN', 'reason', 'Return Reason', 'indicator', 'ReturnReason', NULL, NULL, 1, NULL, NULL, 4, 'Reason from ReturnReason indicator domain'),
 ('ReturnItem', 'REGISTER_RETURN', 'location', 'Intake Location', 'location', NULL, 'Intake', 'INT-01', 1, NULL, 40, 5, 'Active warehouse intake location'),

 ('ReturnItem', 'INITIAL_INSPECT_CONCLUSIVE', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 1, 'Physical condition grade'),
 ('ReturnItem', 'INITIAL_INSPECT_CONCLUSIVE', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, NULL, 1, NULL, NULL, 2, 'Pass, Fail, or Inconclusive'),
 ('ReturnItem', 'INITIAL_INSPECT_CONCLUSIVE', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 3, 'Observed defects or comments'),

 ('ReturnItem', 'INITIAL_INSPECT_INCONCLUSIVE', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 1, 'Preliminary condition grade'),
 ('ReturnItem', 'INITIAL_INSPECT_INCONCLUSIVE', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, 'Inconclusive', 1, NULL, NULL, 2, 'Inconclusive keeps item in AwaitingInspection'),
 ('ReturnItem', 'INITIAL_INSPECT_INCONCLUSIVE', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 3, 'Reason further testing is needed'),

 ('ReturnItem', 'APPROVE_RESTOCK', 'amount', 'Estimated Restock Value ($)', 'number', NULL, NULL, NULL, 1, 0.00, NULL, 1, 'Non-negative estimated saleable value'),
 ('ReturnItem', 'APPROVE_LIQUIDATE', 'amount', 'Liquidation Proceeds ($)', 'number', NULL, NULL, NULL, 1, 0.00, NULL, 1, 'Non-negative expected liquidation proceeds'),
 ('ReturnItem', 'APPROVE_DISPOSE', 'amount', 'Disposal Cost ($)', 'number', NULL, NULL, NULL, 1, 0.00, NULL, 1, 'Non-negative disposal cost'),
 ('ReturnItem', 'WITHDRAW_APPROVAL', 'reason', 'Withdrawal Reason', 'textarea', NULL, NULL, NULL, 1, NULL, 500, 1, 'Required reason for withdrawing approval'),

 ('ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', 'order_number', 'Work Order #', 'integer', NULL, NULL, NULL, 1, 1.00, NULL, 1, 'Latest completed work order number'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 2, 'Condition grade after repair'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, NULL, 1, NULL, NULL, 3, 'Pass or Fail'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_CONCLUSIVE', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 4, 'Post-repair test notes'),

 ('ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', 'order_number', 'Work Order #', 'integer', NULL, NULL, NULL, 1, 1.00, NULL, 1, 'Latest completed work order number'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 2, 'Preliminary condition grade'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, 'Inconclusive', 1, NULL, NULL, 3, 'Inconclusive keeps item in AwaitingFinalInspection'),
 ('ReturnItem', 'POSTREPAIR_INSPECT_INCONCLUSIVE', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 4, 'Reason further testing is needed'),

 ('ReturnItem', 'FINAL_INSPECT_REPAIRED', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 1, 'Final condition grade'),
 ('ReturnItem', 'FINAL_INSPECT_REPAIRED', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, NULL, 1, NULL, NULL, 2, 'Pass or Fail'),
 ('ReturnItem', 'FINAL_INSPECT_REPAIRED', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 3, 'Final check notes'),

 ('ReturnItem', 'FINAL_INSPECT_INCONCLUSIVE', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 1, 'Preliminary condition grade'),
 ('ReturnItem', 'FINAL_INSPECT_INCONCLUSIVE', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, 'Inconclusive', 1, NULL, NULL, 2, 'Inconclusive keeps item in AwaitingFinalInspection'),
 ('ReturnItem', 'FINAL_INSPECT_INCONCLUSIVE', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 3, 'Reason further testing is needed'),

 ('ReturnItem', 'FINAL_INSPECT_RECHECK', 'grade', 'Condition Grade', 'indicator', 'ConditionGrade', NULL, NULL, 1, NULL, NULL, 1, 'Updated condition grade'),
 ('ReturnItem', 'FINAL_INSPECT_RECHECK', 'result', 'Inspection Result', 'indicator', 'InspectionResult', NULL, NULL, 1, NULL, NULL, 2, 'Pass, Fail, or Inconclusive'),
 ('ReturnItem', 'FINAL_INSPECT_RECHECK', 'notes', 'Inspection Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 3, 'Final check notes'),

 ('ReturnItem', 'MOVE_RELOCATE', 'destination', 'Destination Location', 'location', NULL, 'NON_EXIT', NULL, 1, NULL, NULL, 1, 'Any active non-exit warehouse location'),
 ('ReturnItem', 'MOVE_RELOCATE', 'notes', 'Movement Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 500, 2, 'Optional transfer note'),
 ('ReturnItem', 'MOVE_RESTOCK', 'destination', 'Saleable Stock Location', 'location', NULL, 'SaleableStock', NULL, 1, NULL, NULL, 1, 'Destination must have LocationType = SaleableStock'),
 ('ReturnItem', 'MOVE_RESTOCK', 'notes', 'Movement Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 500, 2, 'Optional restock note'),
 ('ReturnItem', 'MOVE_LIQUIDATE', 'destination', 'Liquidation Exit Location', 'location', NULL, 'LiquidationExit', NULL, 1, NULL, NULL, 1, 'Destination must have LocationType = LiquidationExit'),
 ('ReturnItem', 'MOVE_LIQUIDATE', 'notes', 'Movement Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 500, 2, 'Optional liquidation dispatch note'),
 ('ReturnItem', 'MOVE_DISPOSE', 'destination', 'Disposal Exit Location', 'location', NULL, 'DisposalExit', NULL, 1, NULL, NULL, 1, 'Destination must have LocationType = DisposalExit'),
 ('ReturnItem', 'MOVE_DISPOSE', 'notes', 'Movement Notes', 'textarea', NULL, NULL, NULL, 0, NULL, 500, 2, 'Optional disposal note'),

 ('WorkOrder', 'ASSIGN_REPAIR', 'technician_id', 'Assigned Technician', 'user', NULL, 'Technician', NULL, 1, NULL, NULL, 1, 'Active user holding Technician role'),
 ('WorkOrder', 'COMPLETE_REPAIR', 'details', 'Work Details', 'textarea', NULL, NULL, NULL, 0, NULL, 1000, 1, 'Summary of repair work performed'),
 ('WorkOrder', 'COMPLETE_REPAIR', 'labor', 'Total Labor Cost ($)', 'number', NULL, NULL, '0.00', 1, 0.00, NULL, 2, 'Non-negative labor cost'),
 ('WorkOrder', 'COMPLETE_REPAIR', 'parts', 'Total Parts Cost ($)', 'number', NULL, NULL, '0.00', 1, 0.00, NULL, 3, 'Non-negative parts cost'),
 ('WorkOrder', 'CANCEL_WORK_ORDER', 'reason', 'Cancellation Reason', 'textarea', NULL, NULL, NULL, 1, NULL, 500, 1, 'Required reason for cancelling open order'),

 ('VendorClaim', 'SUBMIT_CLAIM', 'requested', 'Requested Claim Amount ($)', 'number', NULL, NULL, NULL, 1, 0.01, NULL, 1, 'Positive claim amount'),
 ('VendorClaim', 'SUBMIT_CLAIM', 'reference', 'Claim Reference', 'text', NULL, NULL, NULL, 0, NULL, 150, 2, 'Vendor RMA or claim ticket number'),
 ('VendorClaim', 'SETTLE_CLAIM', 'amount', 'Settlement Amount ($)', 'number', NULL, NULL, NULL, 1, 0.01, NULL, 1, 'Positive amount <= RequestedAmount'),
 ('VendorClaim', 'DENY_CLAIM', 'reason', 'Denial Reason', 'textarea', NULL, NULL, NULL, 1, NULL, 500, 1, 'Required reason for claim denial'),
 ('VendorClaim', 'CANCEL_CLAIM', 'reason', 'Cancellation Reason', 'textarea', NULL, NULL, NULL, 1, NULL, 500, 1, 'Required reason for cancelling claim');

-- ---------------------------------------------------------------------------
-- Seed RoleEntitlement catalog (Scorecard Principle 3A: entitlements as data)
INSERT INTO RoleEntitlement (RoleID, AssetType, AssetName, PrivilegeList, ColumnScope)
SELECT r.RoleID, e.AssetType, e.AssetName, e.PrivilegeList, e.ColumnScope
FROM (
 -- Common operational reads
 SELECT 'Receiving' AS RoleCode, 'TABLE' AS AssetType, 'ReferenceValue' AS AssetName, 'SELECT' AS PrivilegeList, NULL AS ColumnScope
 UNION ALL SELECT 'Receiving', 'TABLE', 'Location', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'Product', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'Vendor', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'ReturnHeader', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'ReturnItem', 'SELECT', 'Non-financial columns only'
 UNION ALL SELECT 'Receiving', 'TABLE', 'WorkflowTransition', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'WorkflowActionField', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'TABLE', 'RoleEntitlement', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'VIEW', 'vw_open_items', 'SELECT', 'Non-financial'
 UNION ALL SELECT 'Receiving', 'VIEW', 'vw_monthly_return_rate', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'VIEW', 'vw_turnaround_by_outcome', 'SELECT', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_register_return', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_register_return_with_region', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_register_single_return', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_move_item', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_get_indicator_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_get_workflow_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_get_operational_dashboard', 'EXECUTE', 'Non-financial'
 UNION ALL SELECT 'Receiving', 'PROCEDURE', 'sp_get_open_items_page', 'EXECUTE', NULL

 UNION ALL SELECT 'Inspector', 'TABLE', 'ReferenceValue', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'Location', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'Product', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'ReturnHeader', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'ReturnItem', 'SELECT', 'Non-financial columns only'
 UNION ALL SELECT 'Inspector', 'TABLE', 'Inspection', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'WorkflowTransition', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'WorkflowActionField', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'TABLE', 'RoleEntitlement', 'SELECT', NULL
 UNION ALL SELECT 'Inspector', 'VIEW', 'vw_open_items', 'SELECT', 'Non-financial'
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_record_initial_inspection', 'EXECUTE', NULL
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_record_postrepair_inspection', 'EXECUTE', NULL
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_record_final_inspection', 'EXECUTE', NULL
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_get_indicator_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_get_workflow_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_get_operational_dashboard', 'EXECUTE', 'Non-financial'
 UNION ALL SELECT 'Inspector', 'PROCEDURE', 'sp_get_open_items_page', 'EXECUTE', NULL

 UNION ALL SELECT 'Technician', 'TABLE', 'ReferenceValue', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'Location', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'Product', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'ReturnHeader', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'ReturnItem', 'SELECT', 'Non-financial columns only'
 UNION ALL SELECT 'Technician', 'TABLE', 'WorkOrder', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'WorkflowTransition', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'WorkflowActionField', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'TABLE', 'RoleEntitlement', 'SELECT', NULL
 UNION ALL SELECT 'Technician', 'VIEW', 'vw_open_items', 'SELECT', 'Non-financial'
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_start_repair', 'EXECUTE', NULL
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_complete_repair', 'EXECUTE', NULL
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_get_indicator_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_get_workflow_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_get_operational_dashboard', 'EXECUTE', 'Non-financial'
 UNION ALL SELECT 'Technician', 'PROCEDURE', 'sp_get_open_items_page', 'EXECUTE', NULL

 UNION ALL SELECT 'Manager', 'TABLE', 'ReturnItem', 'SELECT', 'All columns (incl. financial)'
 UNION ALL SELECT 'Manager', 'TABLE', 'WorkOrder', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'Inspection', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'InventoryMovement', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'VendorClaim', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'SalesSummary', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'AuditLog', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'Product', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'Vendor', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'WorkflowTransition', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'WorkflowActionField', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'TABLE', 'RoleEntitlement', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_open_items', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_item_recovery', 'SELECT', 'Financial view (Manager only)'
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_monthly_return_rate', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_turnaround_by_outcome', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_item_audit_trail', 'SELECT', 'Unredacted (incl. financial)'
 UNION ALL SELECT 'Manager', 'VIEW', 'vw_master_data_change_history', 'SELECT', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_approve_disposition', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_withdraw_approval', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_assign_repair', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_cancel_work_order', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_enter_monthly_sales', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_submit_claim', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_approve_claim', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_deny_claim', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_cancel_claim', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_settle_claim', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_item_audit_trail', 'EXECUTE', 'Unredacted'
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_item_as_of_snapshot', 'EXECUTE', 'Unredacted'
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_master_audit_trail', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_indicator_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_workflow_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_operational_dashboard', 'EXECUTE', 'Includes financial KPIs'
 UNION ALL SELECT 'Manager', 'PROCEDURE', 'sp_get_open_items_page', 'EXECUTE', NULL

 UNION ALL SELECT 'Administrator', 'TABLE', 'AppUser', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'Role', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'UserRole', 'SELECT,INSERT,DELETE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'Location', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'ReferenceValue', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'WorkflowTransition', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'WorkflowActionField', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'TABLE', 'RoleEntitlement', 'SELECT,INSERT,UPDATE', NULL
 UNION ALL SELECT 'Administrator', 'VIEW', 'vw_master_data_change_history', 'SELECT', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_item_audit_trail', 'EXECUTE', 'Redacted (no financial rows)'
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_item_as_of_snapshot', 'EXECUTE', 'Redacted (no financial fields)'
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_master_audit_trail', 'EXECUTE', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_indicator_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_workflow_metadata', 'EXECUTE', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_operational_dashboard', 'EXECUTE', 'Non-financial'
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_get_open_items_page', 'EXECUTE', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_admin_add_return_reason', 'EXECUTE', NULL
 UNION ALL SELECT 'Administrator', 'PROCEDURE', 'sp_admin_set_transition_active', 'EXECUTE', NULL
) e
JOIN Role r ON r.RoleCode = e.RoleCode;

SELECT Domain, COUNT(*) AS value_count FROM ReferenceValue GROUP BY Domain ORDER BY Domain;
SELECT EntityName, COUNT(*) AS transition_count FROM WorkflowTransition GROUP BY EntityName ORDER BY EntityName;
SELECT r.RoleCode, COUNT(*) AS entitlement_count FROM RoleEntitlement re JOIN Role r ON r.RoleID = re.RoleID GROUP BY r.RoleCode ORDER BY r.RoleCode;
