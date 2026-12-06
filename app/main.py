"""FastAPI Application Service for the Warehouse Returns & Refurbishment ODS."""
from pathlib import Path
from typing import Any

from fastapi import FastAPI, Header, HTTPException, Query
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from .config import load_settings
from .db import AppDatabaseError, dumps_json, open_service_session

settings = load_settings()
app = FastAPI(
    title="Warehouse Returns & Refurbishment App Service",
    version="2.0.0",
    description="Two-identity ODS App Service with metadata-driven workflow & audit trail.",
)

STATIC_DIR = Path(__file__).resolve().parent / "static"
app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


@app.exception_handler(AppDatabaseError)
async def db_error_handler(_request, exc: AppDatabaseError) -> JSONResponse:
    return JSONResponse(
        status_code=exc.http_status,
        content={
            "errorClass": exc.error_class,
            "mysqlErrno": exc.mysql_errno,
            "message": exc.message,
            "callerAction": exc.caller_action,
        },
    )


def _require_actor(x_acting_user: str | None) -> str:
    if not x_acting_user or not x_acting_user.strip():
        raise HTTPException(
            status_code=401,
            detail={
                "errorClass": "FORBIDDEN",
                "message": "X-Acting-User header is required (Principle 3A: on-behalf-of identity).",
            },
        )
    return x_acting_user.strip()


@app.get("/")
def serve_index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/health")
def health() -> dict[str, Any]:
    with open_service_session(settings, acting_login=None) as db:
        build = db.query(
            "SELECT ReleaseTag, LEFT(CommitSHA, 7) AS CommitShort, ScriptCount, MySQLVersion, BuiltAt "
            "FROM SchemaBuild ORDER BY BuildID DESC LIMIT 1"
        )
    return {
        "status": "ok",
        "systemIdentity": settings.app_db_user,
        "database": settings.db_name,
        "schemaBuild": build[0] if build else None,
    }


@app.get("/api/users")
def list_users() -> dict[str, Any]:
    """List active AppUsers and their assigned roles for the identity switcher."""
    with open_service_session(settings, acting_login=None) as db:
        rows = db.query(
            """
            SELECT u.UserID, u.LoginIdentifier, u.DisplayName,
                   GROUP_CONCAT(r.RoleCode ORDER BY r.RoleCode SEPARATOR ',') AS Roles
            FROM AppUser u
            JOIN UserRole ur ON ur.UserID = u.UserID
            JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
            WHERE u.IsActive = 1
            GROUP BY u.UserID, u.LoginIdentifier, u.DisplayName
            ORDER BY u.UserID
            """
        )
    return {"systemIdentity": settings.app_db_user, "users": rows}


@app.get("/api/metadata/indicators")
def get_indicators(
    domain: str | None = Query(default=None),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_indicator_metadata", (domain,))
    rows = res["resultSets"][0] if res["resultSets"] else []
    grouped: dict[str, list[dict[str, Any]]] = {}
    for row in rows:
        grouped.setdefault(row["Domain"], []).append(row)
    return {"indicators": rows, "byDomain": grouped}


@app.get("/api/metadata/lookups")
def get_lookups(x_acting_user: str | None = Header(default=None)) -> dict[str, Any]:
    """Load active Products, Locations (with LocationType), and Technicians."""
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        products = db.query(
            """
            SELECT p.ProductID, p.SKU, p.Description, p.SerialRequired, v.VendorName
            FROM Product p JOIN Vendor v ON v.VendorID = p.VendorID
            WHERE p.IsActive = 1 ORDER BY p.SKU
            """
        )
        locations = db.query(
            """
            SELECT l.LocationID, l.LocationCode, l.LocationName, lt.Code AS LocationType
            FROM Location l
            JOIN ReferenceValue lt ON lt.ReferenceValueID = l.LocationTypeID
            WHERE l.IsActive = 1
            ORDER BY lt.DisplayOrder, l.LocationCode
            """
        )
        technicians = db.query(
            """
            SELECT u.UserID, u.LoginIdentifier, u.DisplayName
            FROM AppUser u
            JOIN UserRole ur ON ur.UserID = u.UserID
            JOIN Role r ON r.RoleID = ur.RoleID
            WHERE u.IsActive = 1 AND r.IsActive = 1 AND r.RoleCode = 'Technician'
            ORDER BY u.DisplayName
            """
        )
    return {"products": products, "locations": locations, "technicians": technicians}


@app.get("/api/metadata/workflow")
def get_workflow_metadata(
    entity: str | None = Query(default=None),
    from_status: str | None = Query(default=None),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_workflow_metadata", (entity, from_status))
    transitions = res["resultSets"][0] if len(res["resultSets"]) > 0 else []
    fields = res["resultSets"][1] if len(res["resultSets"]) > 1 else []
    fields_by_action: dict[str, list[dict[str, Any]]] = {}
    for f in fields:
        fields_by_action.setdefault(f"{f['EntityName']}:{f['ActionCode']}", []).append(f)
    return {"transitions": transitions, "fieldsByAction": fields_by_action}


@app.get("/api/dashboard")
def get_dashboard(x_acting_user: str | None = Header(default=None)) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_operational_dashboard", ())
    kpis = res["resultSets"][0][0] if res["resultSets"] and res["resultSets"][0] else {}
    return {"kpis": kpis}


@app.get("/api/items/open")
def get_open_items(
    status: str | None = Query(default=None),
    location: str | None = Query(default=None),
    search: str | None = Query(default=None),
    overdue_only: bool = Query(default=False),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=25, ge=1, le=200),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc(
            "sp_get_open_items_page",
            (status, location, search, 1 if overdue_only else 0, page, page_size),
        )
    summary = res["resultSets"][0][0] if len(res["resultSets"]) > 0 and res["resultSets"][0] else {}
    rows = res["resultSets"][1] if len(res["resultSets"]) > 1 else []
    return {"summary": summary, "rows": rows}


@app.get("/api/items/{return_id}/{line_number}")
def get_item_detail(
    return_id: int,
    line_number: int,
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        ctx = db.query(
            """
            SELECT u.UserID, MAX(r.RoleCode = 'Manager') AS IsManager
            FROM AppUser u
            JOIN UserRole ur ON ur.UserID = u.UserID
            JOIN Role r ON r.RoleID = ur.RoleID AND r.IsActive = 1
            WHERE u.LoginIdentifier = %s AND u.IsActive = 1
            GROUP BY u.UserID
            """,
            (actor,),
        )
        is_manager = bool(ctx and ctx[0]["IsManager"])
        items = db.query(
            """
            SELECT ri.ReturnID, ri.LineNumber, rh.ExternalReference, rh.ReceivedAt,
                   p.SKU, p.Description AS ProductDescription, p.SerialRequired,
                   ri.SerialNumber, rr.Code AS ReturnReason, st.Code AS ItemStatus,
                   ri.CurrentLocationID, loc.LocationCode, loc.LocationName,
                   oc.Code AS ApprovedOutcome, ap.DisplayName AS ApprovedBy,
                   ri.ApprovedAt, ri.CompletionAt,
                   IF(%s, ri.RestockEstimatedValue, NULL) AS RestockEstimatedValue,
                   IF(%s, ri.LiquidationProceeds, NULL) AS LiquidationProceeds,
                   IF(%s, ri.DisposalCost, NULL) AS DisposalCost
            FROM ReturnItem ri
            JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
            JOIN Product p ON p.ProductID = ri.ProductID
            JOIN ReferenceValue rr ON rr.ReferenceValueID = ri.ReturnReasonID
            JOIN ReferenceValue st ON st.ReferenceValueID = ri.ItemStatusID
            JOIN Location loc ON loc.LocationID = ri.CurrentLocationID
            LEFT JOIN ReferenceValue oc ON oc.ReferenceValueID = ri.ApprovedOutcomeID
            LEFT JOIN AppUser ap ON ap.UserID = ri.ApprovedByUserID
            WHERE ri.ReturnID = %s AND ri.LineNumber = %s
            """,
            (1 if is_manager else 0, 1 if is_manager else 0, 1 if is_manager else 0, return_id, line_number),
        )
        if not items:
            raise HTTPException(status_code=404, detail={"errorClass": "NOT_FOUND", "message": "Return item not found"})
        work_orders = db.query(
            """
            SELECT w.WorkOrderNumber, ws.Code AS WorkOrderStatus, w.AssignedTechnicianUserID,
                   tech.LoginIdentifier AS TechnicianLogin, tech.DisplayName AS TechnicianName,
                   w.CreatedAt, w.StartedAt, w.CompletedAt, w.WorkDetails,
                   IF(%s, w.TotalLaborCost, NULL) AS TotalLaborCost,
                   IF(%s, w.TotalPartsCost, NULL) AS TotalPartsCost
            FROM WorkOrder w
            JOIN ReferenceValue ws ON ws.ReferenceValueID = w.WorkOrderStatusID
            JOIN AppUser tech ON tech.UserID = w.AssignedTechnicianUserID
            WHERE w.ReturnID = %s AND w.LineNumber = %s
            ORDER BY w.WorkOrderNumber DESC
            """,
            (1 if is_manager else 0, 1 if is_manager else 0, return_id, line_number),
        )
        inspections = db.query(
            """
            SELECT ins.InspectionID, it.Code AS InspectionType, cg.Code AS ConditionGrade,
                   ir.Code AS InspectionResult, insp.DisplayName AS InspectorName,
                   ins.InspectedAt, ins.WorkOrderNumber, ins.Notes
            FROM Inspection ins
            JOIN ReferenceValue it ON it.ReferenceValueID = ins.InspectionTypeID
            JOIN ReferenceValue cg ON cg.ReferenceValueID = ins.ConditionGradeID
            JOIN ReferenceValue ir ON ir.ReferenceValueID = ins.InspectionResultID
            JOIN AppUser insp ON insp.UserID = ins.InspectorUserID
            WHERE ins.ReturnID = %s AND ins.LineNumber = %s
            ORDER BY ins.InspectedAt DESC, ins.InspectionID DESC
            """,
            (return_id, line_number),
        )
        claims = db.query(
            """
            SELECT c.ClaimID, v.VendorName, cs.Code AS ClaimStatus,
                   IF(%s, c.RequestedAmount, NULL) AS RequestedAmount,
                   IF(%s, c.SettlementAmount, NULL) AS SettlementAmount,
                   c.SubmittedAt, c.SettledAt, c.ClaimReference
            FROM VendorClaim c
            JOIN Vendor v ON v.VendorID = c.VendorID
            JOIN ReferenceValue cs ON cs.ReferenceValueID = c.ClaimStatusID
            WHERE c.ReturnID = %s AND c.LineNumber = %s
            """,
            (1 if is_manager else 0, 1 if is_manager else 0, return_id, line_number),
        )
    return {
        "includesFinancial": is_manager,
        "item": items[0],
        "workOrders": work_orders,
        "inspections": inspections,
        "claim": claims[0] if claims else None,
    }


class WorkflowExecuteRequest(BaseModel):
    entityName: str
    actionCode: str
    returnId: int | None = None
    lineNumber: int | None = None
    workOrderNumber: int | None = None
    claimId: int | None = None
    sourceLocationId: int | None = None
    fields: dict[str, Any] = {}


@app.post("/api/workflow/execute")
def execute_workflow_action(
    payload: WorkflowExecuteRequest,
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    """Metadata-dispatched execution of workflow actions through controlled procedures."""
    actor = _require_actor(x_acting_user)
    f = payload.fields
    action = payload.actionCode

    with open_service_session(settings, actor, "UI") as db:
        if action == "REGISTER_RETURN":
            ext_ref = f.get("external_ref")
            items = f.get("items")
            if not items:
                items = [
                    {
                        "sku": f.get("sku"),
                        "serial": f.get("serial") or None,
                        "reason": f.get("reason"),
                        "location": f.get("location") or "INT-01",
                    }
                ]
            res = db.call_proc(
                "sp_register_return_with_region",
                (ext_ref, f.get("region") or None, dumps_json(items)),
            )
        elif action in ("INITIAL_INSPECT_CONCLUSIVE", "INITIAL_INSPECT_INCONCLUSIVE"):
            res = db.call_proc(
                "sp_record_initial_inspection",
                (payload.returnId, payload.lineNumber, f.get("grade"), f.get("result"), f.get("notes") or None),
            )
        elif action in ("APPROVE_REPAIR", "APPROVE_RESTOCK", "APPROVE_LIQUIDATE", "APPROVE_DISPOSE"):
            outcome_map = {
                "APPROVE_REPAIR": "Repair",
                "APPROVE_RESTOCK": "Restock",
                "APPROVE_LIQUIDATE": "Liquidate",
                "APPROVE_DISPOSE": "Dispose",
            }
            amt = None if action == "APPROVE_REPAIR" else f.get("amount")
            res = db.call_proc(
                "sp_approve_disposition",
                (payload.returnId, payload.lineNumber, outcome_map[action], amt),
            )
        elif action == "WITHDRAW_APPROVAL":
            res = db.call_proc("sp_withdraw_approval", (payload.returnId, payload.lineNumber, f.get("reason")))
        elif action == "ASSIGN_REPAIR":
            res = db.call_proc("sp_assign_repair", (payload.returnId, payload.lineNumber, f.get("technician_id")))
        elif action == "START_REPAIR":
            res = db.call_proc("sp_start_repair", (payload.returnId, payload.lineNumber, payload.workOrderNumber))
        elif action == "COMPLETE_REPAIR":
            res = db.call_proc(
                "sp_complete_repair",
                (
                    payload.returnId,
                    payload.lineNumber,
                    payload.workOrderNumber,
                    f.get("details") or None,
                    f.get("labor"),
                    f.get("parts"),
                ),
            )
        elif action == "CANCEL_WORK_ORDER":
            res = db.call_proc(
                "sp_cancel_work_order",
                (payload.returnId, payload.lineNumber, payload.workOrderNumber, f.get("reason")),
            )
        elif action in ("POSTREPAIR_INSPECT_CONCLUSIVE", "POSTREPAIR_INSPECT_INCONCLUSIVE"):
            res = db.call_proc(
                "sp_record_postrepair_inspection",
                (
                    payload.returnId,
                    payload.lineNumber,
                    f.get("order_number") or payload.workOrderNumber,
                    f.get("grade"),
                    f.get("result"),
                    f.get("notes") or None,
                ),
            )
        elif action in ("FINAL_INSPECT_REPAIRED", "FINAL_INSPECT_INCONCLUSIVE", "FINAL_INSPECT_RECHECK"):
            res = db.call_proc(
                "sp_record_final_inspection",
                (payload.returnId, payload.lineNumber, f.get("grade"), f.get("result"), f.get("notes") or None),
            )
        elif action in ("MOVE_RELOCATE", "MOVE_RESTOCK", "MOVE_LIQUIDATE", "MOVE_DISPOSE"):
            move_map = {
                "MOVE_RELOCATE": "Relocate",
                "MOVE_RESTOCK": "Restock",
                "MOVE_LIQUIDATE": "Liquidate",
                "MOVE_DISPOSE": "Dispose",
            }
            res = db.call_proc(
                "sp_move_item",
                (
                    payload.returnId,
                    payload.lineNumber,
                    payload.sourceLocationId,
                    f.get("destination"),
                    move_map[action],
                    f.get("notes") or None,
                ),
            )
        elif action == "SUBMIT_CLAIM":
            res = db.call_proc(
                "sp_submit_claim",
                (payload.returnId, payload.lineNumber, f.get("requested"), f.get("reference") or None),
            )
        elif action == "APPROVE_CLAIM":
            res = db.call_proc("sp_approve_claim", (payload.claimId,))
        elif action == "SETTLE_CLAIM":
            res = db.call_proc("sp_settle_claim", (payload.claimId, f.get("amount")))
        elif action == "DENY_CLAIM":
            res = db.call_proc("sp_deny_claim", (payload.claimId, f.get("reason")))
        elif action == "CANCEL_CLAIM":
            res = db.call_proc("sp_cancel_claim", (payload.claimId, f.get("reason")))
        else:
            raise HTTPException(
                status_code=400,
                detail={"errorClass": "VALIDATION", "message": f"Unsupported actionCode: {action}"},
            )

    return {"ok": True, "actionCode": action, "resultSets": res["resultSets"], "warnings": res["warnings"]}


@app.get("/api/audit/item")
def get_item_audit(
    external_ref: str = Query(...),
    line_number: int | None = Query(default=None),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=25, ge=1, le=200),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_item_audit_trail", (external_ref, line_number, page, page_size))
    summary = res["resultSets"][0][0] if len(res["resultSets"]) > 0 and res["resultSets"][0] else {}
    rows = res["resultSets"][1] if len(res["resultSets"]) > 1 else []
    return {"summary": summary, "rows": rows}


@app.get("/api/audit/snapshot")
def get_item_snapshot(
    external_ref: str = Query(...),
    line_number: int | None = Query(default=None),
    as_of: str | None = Query(default=None),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    as_of_clean = as_of.replace("T", " ").strip() if as_of and as_of.strip() else None
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_item_as_of_snapshot", (external_ref, line_number, as_of_clean))
    return {
        "items": res["resultSets"][0] if len(res["resultSets"]) > 0 else [],
        "workOrders": res["resultSets"][1] if len(res["resultSets"]) > 1 else [],
        "claims": res["resultSets"][2] if len(res["resultSets"]) > 2 else [],
    }


@app.get("/api/audit/master")
def get_master_audit(
    entity: str | None = Query(default=None),
    page: int = Query(default=1, ge=1),
    page_size: int = Query(default=25, ge=1, le=200),
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_get_master_audit_trail", (entity, page, page_size))
    summary = res["resultSets"][0][0] if len(res["resultSets"]) > 0 and res["resultSets"][0] else {}
    rows = res["resultSets"][1] if len(res["resultSets"]) > 1 else []
    return {"summary": summary, "rows": rows}


@app.get("/api/admin/metadata")
def get_admin_metadata(x_acting_user: str | None = Header(default=None)) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        transitions = db.query(
            """
            SELECT wt.TransitionID, wt.EntityName, wt.ActionCode, wt.ActionLabel,
                   fs.Code AS FromStatusCode, ts.Code AS ToStatusCode,
                   r.RoleCode AS RequiredRoleCode, wt.ProcedureName, wt.IsActive
            FROM WorkflowTransition wt
            LEFT JOIN ReferenceValue fs ON fs.ReferenceValueID = wt.FromStatusID
            JOIN ReferenceValue ts ON ts.ReferenceValueID = wt.ToStatusID
            JOIN Role r ON r.RoleID = wt.RequiredRoleID
            ORDER BY wt.EntityName, wt.DisplayOrder, wt.TransitionID
            """
        )
        entitlements = db.query(
            """
            SELECT re.EntitlementID, r.RoleCode, re.AssetType, re.AssetName,
                   re.PrivilegeList, re.ColumnScope, re.IsActive
            FROM RoleEntitlement re
            JOIN Role r ON r.RoleID = re.RoleID
            ORDER BY r.RoleCode, re.AssetType, re.AssetName
            """
        )
    return {"transitions": transitions, "entitlements": entitlements}


class AddReasonRequest(BaseModel):
    code: str
    description: str
    displayOrder: int = 99


@app.post("/api/admin/return-reasons")
def admin_add_reason(
    payload: AddReasonRequest,
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        res = db.call_proc("sp_admin_add_return_reason", (payload.code, payload.description, payload.displayOrder))
    return {"ok": True, "resultSets": res["resultSets"]}


class ToggleTransitionRequest(BaseModel):
    isActive: bool


@app.patch("/api/admin/workflow-transitions/{transition_id}")
def admin_toggle_transition(
    transition_id: int,
    payload: ToggleTransitionRequest,
    x_acting_user: str | None = Header(default=None),
) -> dict[str, Any]:
    actor = _require_actor(x_acting_user)
    with open_service_session(settings, actor, "UI") as db:
        db.call_proc("sp_admin_set_transition_active", (transition_id, 1 if payload.isActive else 0))
    return {"ok": True, "transitionId": transition_id, "isActive": payload.isActive}


if __name__ == "__main__":
    import uvicorn

    uvicorn.run("app.main:app", host="127.0.0.1", port=settings.app_port, reload=True)
