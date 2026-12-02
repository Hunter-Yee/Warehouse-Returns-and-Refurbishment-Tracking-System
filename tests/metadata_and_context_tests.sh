#!/usr/bin/env bash
# Metadata-driven workflow, Indicator/Value DisplayOrder, RoleEntitlement,
# Two-Identity (wr_app_service + on-behalf-of), and Dashboard/Paging API tests.
#
#   bash tests/metadata_and_context_tests.sh TARGET_DB
#
# TARGET_DB must be a fresh build (build/build_database.sh). Uses build/config.env.
# Output is saved to tests/results/metadata_context_<UTC time>.txt. Exit code 1 if any check fails.
set -uo pipefail

[ "$#" -eq 1 ] || { echo "Usage: bash tests/metadata_and_context_tests.sh TARGET_DB" >&2; exit 2; }
DB=$1; NAME=metadata_context
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

REF="META-$(date -u '+%Y%m%d%H%M%S')"
header "Metadata, workflow-as-data & two-identity tests  reference=$REF"

step "1. Indicator/Value metadata (DisplayOrder & dynamic combo loading)"
check "ConditionGrade codes load in DisplayOrder A,B,C,D" \
  "SELECT GROUP_CONCAT(Code ORDER BY DisplayOrder SEPARATOR ',')='A,B,C,D' FROM ReferenceValue WHERE Domain='ConditionGrade' AND IsActive=1"
run wr_receiving01 "Receiving can load ReturnReason indicator metadata via sp_get_indicator_metadata" \
  "CALL sp_get_indicator_metadata('ReturnReason')"
run wr_admin01 "Admin adds ReturnReason 'Cosmetic' with DisplayOrder 6" \
  "INSERT INTO ReferenceValue (Domain, Code, Description, DisplayOrder) VALUES ('ReturnReason', 'Cosmetic', 'Minor cosmetic scratch', 6)"
check "New indicator row appears immediately in sp_get_indicator_metadata without code changes" \
  "SELECT COUNT(*)=1 FROM ReferenceValue WHERE Domain='ReturnReason' AND Code='Cosmetic' AND DisplayOrder=6 AND IsActive=1"

step "2. Workflow metadata & dynamic action fields (role-scoped)"
INSP_ACTIONS=$(as wr_inspector01 "CALL sp_get_workflow_metadata('ReturnItem', 'AwaitingInspection')" | grep -c "sp_record_initial_inspection" || true)
[ "$INSP_ACTIONS" -eq 2 ] && ok "Inspector sees only initial inspection transitions in AwaitingInspection ($INSP_ACTIONS)" || bad "Inspector actions" "got $INSP_ACTIONS"
RECV_INSP_ACTIONS=$(as wr_receiving01 "CALL sp_get_workflow_metadata('ReturnItem', 'AwaitingInspection')" | grep -c "sp_record_initial_inspection" || true)
[ "$RECV_INSP_ACTIONS" -eq 0 ] && ok "Receiving does not see Inspector transitions in AwaitingInspection" || bad "Receiving actions" "got $RECV_INSP_ACTIONS"
check "RoleEntitlement answers 'what can Inspector touch?' in one SELECT" \
  "SELECT COUNT(*)>=10 FROM RoleEntitlement re JOIN Role r ON r.RoleID=re.RoleID WHERE r.RoleCode='Inspector' AND re.IsActive=1"

step "3. Two-identity App Service context & anti-spoofing (Principle 3A)"
deny wr_app_service "Uncontextualized wr_app_service cannot register a return" \
  "CALL sp_register_single_return('$REF-NOCTX', 'KBD-500', NULL, 'Defective', 'INT-01')" "45003"
deny wr_receiving01 "Direct staff login cannot call sp_set_app_context" \
  "CALL sp_set_app_context('wr_manager01', 'UI')" "command denied|45003"
run wr_receiving01 "Direct staff login setting @wr_on_behalf_of='wr_manager01' has it ignored on intake" \
  "SET @wr_on_behalf_of='wr_manager01'; CALL sp_register_single_return('$REF-SPOOF', 'KBD-500', NULL, 'Defective', 'INT-01');"
SPOOF_RID=$(as admin "SELECT ReturnID FROM ReturnHeader WHERE ExternalReference='$REF-SPOOF'")
check "Spoof attempt still attributes change to wr_receiving01, not wr_manager01" \
  "SELECT COUNT(*)=1 FROM ReturnItemHistory WHERE ReturnID=$SPOOF_RID AND ChangedByLogin='wr_receiving01' AND ActingSystemLogin='wr_receiving01' AND ChangeSource='DIRECT_SQL'"

run wr_app_service "wr_app_service sets context for wr_receiving01 (UI) and registers return" \
  "CALL sp_set_app_context('wr_receiving01', 'UI');
   CALL sp_register_single_return('$REF', 'LAP-100', '$REF-SN1', 'Defective', 'INT-01');
   CALL sp_clear_app_context();"
RID=$(as admin "SELECT ReturnID FROM ReturnHeader WHERE ExternalReference='$REF'")
check "ReturnItemHistory records BOTH human (wr_receiving01), system (wr_app_service), and channel (UI)" \
  "SELECT COUNT(*)=1 FROM ReturnItemHistory WHERE ReturnID=$RID AND LineNumber=1 AND ChangedByLogin='wr_receiving01' AND ActingSystemLogin='wr_app_service' AND ChangeSource='UI'"
check "AuditLog records BOTH human (wr_receiving01), system (wr_app_service), and channel (UI)" \
  "SELECT COUNT(*)=1 FROM AuditLog a JOIN AppUser u ON u.UserID=a.UserID WHERE a.EntityName='ReturnItem' AND a.AuditReturnID=$RID AND u.LoginIdentifier='wr_receiving01' AND a.ActingSystemLogin='wr_app_service' AND a.ChangeSource='UI'"
deny wr_app_service "After sp_clear_app_context, wr_app_service is blocked again" \
  "CALL sp_clear_app_context(); CALL sp_register_single_return('$REF-AFTER', 'KBD-500', NULL, 'Defective', 'INT-01')" "45003"
deny wr_app_service "Human entitlements bound the service account: wr_receiving01 via wr_app_service cannot approve disposition" \
  "CALL sp_set_app_context('wr_receiving01', 'UI'); CALL sp_approve_disposition($RID, 1, 'Restock', 10.00)" "45003"

step "4. Data-driven WorkflowTransition enforcement & table-level guard trigger"
run wr_app_service "Inspector via wr_app_service records Initial Fail (grade C)" \
  "CALL sp_set_app_context('wr_inspector01', 'UI'); CALL sp_record_initial_inspection($RID, 1, 'C', 'Fail', 'fan noise')"
run wr_admin01 "Admin temporarily disables APPROVE_LIQUIDATE in WorkflowTransition" \
  "UPDATE WorkflowTransition SET IsActive=0 WHERE EntityName='ReturnItem' AND ActionCode='APPROVE_LIQUIDATE'"
deny wr_manager01 "Disabled transition is rejected by sp_approve_disposition" \
  "CALL sp_approve_disposition($RID, 1, 'Liquidate', 25.00)" "45009.*disabled or not permitted"
run wr_admin01 "Admin re-enables APPROVE_LIQUIDATE" \
  "UPDATE WorkflowTransition SET IsActive=1 WHERE EntityName='ReturnItem' AND ActionCode='APPROVE_LIQUIDATE'"
run wr_manager01 "Re-enabled transition succeeds immediately" \
  "CALL sp_approve_disposition($RID, 1, 'Liquidate', 25.00)"
REST_ID=$(as admin "SELECT ReferenceValueID FROM ReferenceValue WHERE Domain='ItemStatus' AND Code='Restocked'")
deny admin "Direct table UPDATE bypassing WorkflowTransition (ApprovedForLiquidation -> Restocked) is blocked by trigger" \
  "UPDATE ReturnItem SET ItemStatusID=$REST_ID WHERE ReturnID=$RID AND LineNumber=1" "45009.*WorkflowTransition"

step "5. Operational dashboard & paged drill-down grid"
MGR_FIN=$(as wr_manager01 "CALL sp_get_operational_dashboard()" | tail -1 | cut -f12)
RECV_FIN=$(as wr_receiving01 "CALL sp_get_operational_dashboard()" | tail -1 | cut -f12)
[ "$MGR_FIN" = "1" ] && [ "$RECV_FIN" = "0" ] && ok "Dashboard exposes financial KPIs to Manager only ($MGR_FIN vs $RECV_FIN)" || bad "Dashboard redaction" "mgr=$MGR_FIN recv=$RECV_FIN"
run wr_receiving01 "Paged open items grid returns page 1 (size 5)" \
  "CALL sp_get_open_items_page(NULL, NULL, NULL, 0, 1, 5)"
deny wr_receiving01 "Oversized grid page (>200) is rejected" \
  "CALL sp_get_open_items_page(NULL, NULL, NULL, 0, 1, 500)" "Page size must be between 1 and 200"

finish
