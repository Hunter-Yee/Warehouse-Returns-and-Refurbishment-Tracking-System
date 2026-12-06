#!/usr/bin/env python3
"""Application service API tests (final project Part 1): API-01 .. API-07.

  warehouse/.venv/bin/python tests/app_api_tests.py <TARGET_DB>

Starts the FastAPI service (app/main.py) on a free local port against <TARGET_DB> and calls
it over HTTP exactly as the GUI does (X-Acting-User header, wr_app_service system identity).
Oracle: direct queries by the setup account. Needs app/requirements.txt installed in the
interpreter running this file. Output is saved to tests/results/app_api_<UTC time>.txt.
"""
from __future__ import annotations

import json
import os
import re
import socket
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "warehouse"))
from common import _load_env_file, load_settings, mysql_connect  # noqa: E402
import dataclasses  # noqa: E402

if len(sys.argv) != 2 or not re.fullmatch(r"[A-Za-z][A-Za-z0-9_]*", sys.argv[1]):
    sys.exit("usage: tests/app_api_tests.py <TARGET_DB>")
DB = sys.argv[1]
stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
OUT = ROOT / "tests" / "results" / f"app_api_{stamp}.txt"
OUT.parent.mkdir(parents=True, exist_ok=True)
log = open(OUT, "w")
PASS = FAIL = 0


def say(m=""):
    print(m)
    log.write(m + "\n")


def check(name, cond, detail=""):
    global PASS, FAIL
    if cond:
        PASS += 1
        say(f"PASS  {name}")
    else:
        FAIL += 1
        say(f"FAIL  {name}" + (f" ({detail})" if detail else ""))


def step(t):
    say(f"\n## {t}")


cfg = _load_env_file(ROOT / "build" / "config.env")
S = dataclasses.replace(load_settings(), db_name=DB)
admin = mysql_connect(S, cfg.get("DB_ADMIN_USER", "root"), cfg.get("DB_ADMIN_PASSWORD", ""))


def q1(sql, args=None):
    with admin.cursor() as c:
        c.execute(sql, args)
        return c.fetchone()


with socket.socket() as sk:
    sk.bind(("127.0.0.1", 0))
    PORT = sk.getsockname()[1]
BASE = f"http://127.0.0.1:{PORT}"
env = dict(os.environ, WR_DB_NAME=DB)
server = subprocess.Popen([sys.executable, "-m", "uvicorn", "app.main:app", "--host", "127.0.0.1", "--port", str(PORT)],
                          cwd=ROOT, env=env, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def call(method, path, user=None, body=None, params=None):
    url = BASE + path + ("?" + urllib.parse.urlencode(params) if params else "")
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method)
    req.add_header("Content-Type", "application/json")
    if user:
        req.add_header("X-Acting-User", user)
    try:
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status, json.loads(r.read() or b"null")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"null")
        except ValueError:
            return e.code, None


try:
    for _ in range(60):
        try:
            if call("GET", "/api/health")[0] == 200:
                break
        except OSError:
            time.sleep(0.25)
    say(f"# App service API tests on {DB} ({stamp}), service on port {PORT}")

    step("API-01  Health: the service connects with its own system identity (FR-21)")
    st, h = call("GET", "/api/health")
    check("GET /api/health is OK and reports systemIdentity wr_app_service", st == 200 and h.get("systemIdentity") == "wr_app_service", str(h))
    st, _ = call("GET", "/api/dashboard")
    check("A request without an acting user is refused", st in (400, 401, 403), str(st))

    step("API-02  Dashboard metrics match the ODS (FR-16)")
    st, d = call("GET", "/api/dashboard", "wr_manager01")
    k = d["kpis"]
    open_ods = q1("SELECT COUNT(*) FROM ReturnItem WHERE CompletionAt IS NULL")[0]
    today_ods = q1("SELECT COUNT(*) FROM ReturnItem ri JOIN ReturnHeader rh ON rh.ReturnID=ri.ReturnID WHERE rh.ReceivedAt >= UTC_DATE()")[0]
    check(f"TotalOpenItems = ODS open units ({open_ods})", k["TotalOpenItems"] == open_ods, str(k["TotalOpenItems"]))
    check(f"ReceivedTodayCount = ODS units received today ({today_ods})", k["ReceivedTodayCount"] == today_ods, str(k["ReceivedTodayCount"]))
    check("Manager dashboard includes financial tiles", k["IncludesFinancial"] == 1 and k["OpenPipelineEstRecovery"] is not None)
    st, d2 = call("GET", "/api/dashboard", "wr_receiving01")
    check("Receiving dashboard has the financial tiles redacted", d2["kpis"]["IncludesFinancial"] == 0
          and d2["kpis"]["OpenPipelineEstRecovery"] is None, str(d2["kpis"].get("OpenPipelineEstRecovery")))

    step("API-03  Drill-down grid loads one page at a time (FR-17, FR-18)")
    st, p1 = call("GET", "/api/items/open", "wr_receiving01", params={"page": 1, "page_size": 25})
    s1 = p1["summary"]
    check(f"Page 1 returns 25 rows and TotalRows = open units ({open_ods})",
          len(p1["rows"]) == min(25, open_ods) and s1["TotalRows"] == open_ods, f"{len(p1['rows'])} rows, total {s1['TotalRows']}")
    st, p2 = call("GET", "/api/items/open", "wr_receiving01", params={"page": 2, "page_size": 25})
    keys1 = {(r["ReturnID"], r["LineNumber"]) for r in p1["rows"]}
    keys2 = {(r["ReturnID"], r["LineNumber"]) for r in p2["rows"]}
    check("Page 2 is a separate load with different rows", bool(keys2) and not (keys1 & keys2) if open_ods > 25 else True)
    status = "AwaitingInspection"
    st, f = call("GET", "/api/items/open", "wr_receiving01", params={"status": status, "page": 1, "page_size": 25})
    n_status = q1("""SELECT COUNT(*) FROM ReturnItem ri JOIN ReferenceValue s ON s.ReferenceValueID=ri.ItemStatusID
                     WHERE ri.CompletionAt IS NULL AND s.Code=%s""", (status,))[0]
    check(f"Drill-down by status returns only {status} rows, total = ODS ({n_status})",
          f["summary"]["TotalRows"] == n_status and all(r["ItemStatus"] == status for r in f["rows"]))
    st, _ = call("GET", "/api/items/open", "wr_receiving01", params={"page": 1, "page_size": 500})
    check("Page size above 200 is rejected (never a full-table load)", st == 422, str(st))
    if p1["rows"]:
        r0 = p1["rows"][0]
        st, det = call("GET", f"/api/items/{r0['ReturnID']}/{r0['LineNumber']}", "wr_receiving01")
        check("Clicking a grid row opens the unit detail", st == 200 and det is not None, str(st))

    step("API-04  Screens come from metadata, scoped by role (FR-19)")
    st, wf = call("GET", "/api/metadata/workflow", "wr_receiving01", params={"entity": "ReturnItem"})
    fields = {f_["FieldName"]: f_ for f_ in wf["fieldsByAction"].get("ReturnItem:REGISTER_RETURN", [])}
    check("Intake form fields are the WorkflowActionField rows (external_ref, region, sku, serial, reason, location)",
          set(fields) == {"external_ref", "region", "sku", "serial", "reason", "location"}, str(sorted(fields)))
    check("Region field is an indicator bound to the Region domain and required",
          fields.get("region", {}).get("IndicatorDomain") == "Region" and fields["region"]["IsRequired"] == 1)
    st, ind = call("GET", "/api/metadata/indicators", "wr_receiving01", params={"domain": "Region"})
    codes = [r["Code"] for r in ind["indicators"]]
    check("Region drop-down options come from ReferenceValue in DisplayOrder", codes == ["Northeast", "Southeast", "Midwest", "Southwest", "West"], str(codes))
    st, wfi = call("GET", "/api/metadata/workflow", "wr_inspector01", params={"entity": "ReturnItem"})
    check("Inspector is not offered the Receiving-only intake action",
          not any(t["ActionCode"] == "REGISTER_RETURN" for t in wfi["transitions"]))

    step("API-05  Intake through the app records region and both identities (FR-21, FR-22)")
    ref = f"API05-{uuid.uuid4().hex[:6].upper()}"
    body = {"entityName": "ReturnItem", "actionCode": "REGISTER_RETURN",
            "fields": {"external_ref": ref, "region": "Southwest",
                       "items": [{"sku": "KBD-500", "serial": None, "reason": "Defective", "location": "INT-01"}]}}
    st, res = call("POST", "/api/workflow/execute", "wr_receiving01", body)
    check("REGISTER_RETURN succeeds", st == 200 and res.get("ok"), str(res)[:120])
    row = q1("""SELECT r.Code, h.ChangedByLogin, h.ActingSystemLogin, h.ChangeSource FROM ReturnHeader rh
                JOIN ReferenceValue r ON r.ReferenceValueID=rh.RegionID JOIN ReturnHeaderHistory h ON h.ReturnID=rh.ReturnID
                WHERE rh.ExternalReference=%s""", (ref,))
    check("Header stored with region Southwest; history = wr_receiving01 via wr_app_service, source UI",
          row == ("Southwest", "wr_receiving01", "wr_app_service", "UI"), str(row))
    body["fields"]["external_ref"] = ref + "X"
    body["fields"]["region"] = "Atlantis"
    st, res = call("POST", "/api/workflow/execute", "wr_receiving01", body)
    check("Unknown region is rejected by the database", st >= 400 and "region" in json.dumps(res).lower(), f"{st} {str(res)[:100]}")
    body["fields"]["region"] = "West"
    st, res = call("POST", "/api/workflow/execute", "wr_inspector01", body)
    check("An Inspector cannot register a return through the app", st >= 400, str(st))

    step("API-06  Audit trail screen: history, as-of snapshot, redaction (FR-20)")
    st, ins = call("POST", "/api/workflow/execute", "wr_inspector01",
                   {"entityName": "ReturnItem", "actionCode": "INITIAL_INSPECT_CONCLUSIVE",
                    "returnId": q1("SELECT ReturnID FROM ReturnHeader WHERE ExternalReference=%s", (ref,))[0], "lineNumber": 1,
                    "fields": {"grade": "B", "result": "Pass", "notes": "API-06"}})
    check("Inspector records an inspection through the app", st == 200, str(ins)[:120])
    st, au = call("GET", "/api/audit/item", "wr_manager01", params={"external_ref": ref})
    check("Audit search by external reference returns the unit's events with who/when",
          st == 200 and au["summary"]["TotalRows"] >= 2 and all(r.get("ChangedBy") and r.get("EventAt") for r in au["rows"]), str(au)[:160])
    first_at = q1("SELECT MIN(ValidFrom) FROM ReturnItemHistory h JOIN ReturnHeader rh ON rh.ReturnID=h.ReturnID WHERE rh.ExternalReference=%s", (ref,))[0]
    st, snap = call("GET", "/api/audit/snapshot", "wr_manager01", params={"external_ref": ref, "as_of": first_at.isoformat(sep=" ")})
    check("As-of snapshot at intake time shows the unit as AwaitingInspection", st == 200 and "AwaitingInspection" in json.dumps(snap), str(snap)[:160])
    st, snap2 = call("GET", "/api/audit/snapshot", "wr_manager01", params={"external_ref": ref})
    check("Current snapshot shows AwaitingDecision after the inspection", st == 200 and "AwaitingDecision" in json.dumps(snap2), str(snap2)[:160])
    st, au_r = call("GET", "/api/audit/item", "wr_receiving01", params={"external_ref": ref})
    check("Non-Managers get the audit trail too (redacted rows, no error)", st == 200, str(st))
    st, ma = call("GET", "/api/audit/master", "wr_admin01", params={"page": 1, "page_size": 10})
    check("Master-data change history is paged (10 rows max)", st == 200 and len(ma["rows"]) <= 10, str(st))

    step("API-07  Static GUI is served")
    with urllib.request.urlopen(BASE + "/", timeout=10) as r:
        html = r.read().decode()
    check("GET / serves the single-page GUI", r.status == 200 and "<html" in html.lower())
finally:
    server.terminate()
    server.wait(timeout=10)
    admin.close()

say(f"\n## Summary: {PASS} passed, {FAIL} failed")
log.close()
print(f"Saved: {OUT}")
sys.exit(1 if FAIL else 0)
