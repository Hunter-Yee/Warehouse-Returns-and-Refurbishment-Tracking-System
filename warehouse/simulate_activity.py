#!/usr/bin/env python3
"""Simulate a slice of intraday warehouse activity in the ODS (for the live demo).

Every change goes through the real controlled procedures, logged in as the staff accounts
(wr_receiving01, wr_inspector01, wr_manager01), so workflow rules, history (audit) tables and
the warehouse watermark behave exactly as they do for the GUI. Candidate items are found
with the read-only wr_etl login.

  python3 warehouse/simulate_activity.py                 default slice (see --help)
  python3 warehouse/simulate_activity.py --receive 20 --complete 40

Then run `python3 warehouse/etl.py run` and `python3 warehouse/report.py PB-04 PB-10`:
only the touched units are swept, and the current quarter's revenue/profit move.
"""
from __future__ import annotations

import argparse
import json
import random
import sys
from collections import Counter
from decimal import Decimal
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from common import load_settings, mysql_connect  # noqa: E402

REGIONS = ["Northeast", "Southeast", "Midwest", "Southwest", "West"]
EXIT_FOR = {  # approved status -> (destination location, movement type)
    "ApprovedForRestock": ("SALE-01", "Restock"),
    "ApprovedForLiquidation": ("LIQ-01", "Liquidate"),
    "ApprovedForDisposal": ("DIS-01", "Dispose"),
}
PRICE = {"LAP-100": 649, "MON-200": 189, "TOA-300": 39, "CHA-400": 229, "KBD-500": 29}


def q(conn, sql, args=None):
    with conn.cursor() as c:
        c.execute(sql, args)
        return c.fetchall()


def call(conn, proc, args):
    with conn.cursor() as c:
        c.callproc(proc, args)
        while c.nextset():
            pass


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--receive", type=int, default=12, help="new returns to register")
    ap.add_argument("--inspect", type=int, default=20, help="items to inspect")
    ap.add_argument("--approve", type=int, default=15, help="decisions to approve")
    ap.add_argument("--complete", type=int, default=30, help="approved items to move out (completes them)")
    ap.add_argument("--settle", type=int, default=5, help="approved vendor claims to settle")
    ap.add_argument("--seed", type=int, default=None)
    a = ap.parse_args()
    rng = random.Random(a.seed)

    s = load_settings()
    if not s.demo_password:
        sys.exit("DEMO_PASSWORD is not set in build/config.env")
    etl = mysql_connect(s)
    recv = mysql_connect(s, "wr_receiving01", s.demo_password)
    insp = mysql_connect(s, "wr_inspector01", s.demo_password)
    mgr = mysql_connect(s, "wr_manager01", s.demo_password)
    done: Counter = Counter()
    errors: Counter = Counter()

    def attempt(label, conn, proc, args):
        try:
            call(conn, proc, args)
            done[label] += 1
        except Exception as exc:  # a business rule rejected it: count and move on
            errors[f"{label}: {exc.args[-1] if exc.args else exc}"] += 1

    # 1. Receiving registers new returns (region captured, 1-3 units each).
    products = q(etl, "SELECT SKU, SerialRequired FROM Product WHERE IsActive = 1")
    reasons = [r[0] for r in q(etl, "SELECT Code FROM ReferenceValue WHERE Domain='ReturnReason' AND IsActive=1")]
    for _ in range(a.receive):
        ref = f"SIM-{rng.randrange(16**8):08X}"
        items = []
        for ln in range(rng.randint(1, 3)):
            sku, serial_req = rng.choice(products)
            items.append({"sku": sku, "serial": f"{ref}-SN{ln + 1}" if serial_req else None,
                          "reason": rng.choice(reasons), "location": "INT-01"})
        attempt("returns registered", recv, "sp_register_return_with_region", (ref, rng.choice(REGIONS), json.dumps(items)))

    # 2. Inspector inspects the oldest items awaiting inspection.
    for rid, ln in q(etl, """SELECT ri.ReturnID, ri.LineNumber FROM ReturnItem ri
                             JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
                             JOIN ReturnHeader rh ON rh.ReturnID = ri.ReturnID
                             WHERE s.Code = 'AwaitingInspection' ORDER BY rh.ReceivedAt LIMIT %s""", (a.inspect,)):
        grade, result = rng.choice([("A", "Pass"), ("B", "Pass"), ("B", "Pass"), ("C", "Fail"), ("D", "Fail")])
        attempt("items inspected", insp, "sp_record_initial_inspection", (rid, ln, grade, result, "Simulated intraday inspection"))

    # 3. Manager decides: Pass A/B -> Restock (estimated value), Fail -> Liquidate or Dispose.
    for rid, ln, sku, grade, result in q(etl, """
            SELECT ri.ReturnID, ri.LineNumber, p.SKU, g.Code, r.Code
            FROM ReturnItem ri
            JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID AND s.Code = 'AwaitingDecision'
            JOIN Product p ON p.ProductID = ri.ProductID
            JOIN Inspection i ON i.InspectionID = (SELECT MAX(i2.InspectionID) FROM Inspection i2
                                                   WHERE i2.ReturnID = ri.ReturnID AND i2.LineNumber = ri.LineNumber)
            JOIN ReferenceValue g ON g.ReferenceValueID = i.ConditionGradeID
            JOIN ReferenceValue r ON r.ReferenceValueID = i.InspectionResultID
            WHERE NOT EXISTS (SELECT 1 FROM WorkOrder w WHERE w.ReturnID = ri.ReturnID AND w.LineNumber = ri.LineNumber)
            ORDER BY ri.ReturnID LIMIT %s""", (a.approve,)):
        price = PRICE.get(sku, 99)
        if result == "Pass" and grade in ("A", "B"):
            outcome, amount = "Restock", round(price * rng.uniform(0.55, 0.85), 2)
        elif grade == "D":
            outcome, amount = "Dispose", round(rng.uniform(5, 25), 2)
        else:
            outcome, amount = "Liquidate", round(price * rng.uniform(0.12, 0.35), 2)
        attempt(f"approved for {outcome.lower()}", mgr, "sp_approve_disposition", (rid, ln, outcome, Decimal(str(amount))))

    # 4. Receiving moves approved items to their exit location: this COMPLETES them (revenue).
    locs = {code: lid for code, lid in q(etl, "SELECT LocationCode, LocationID FROM Location")}
    for rid, ln, status, src in q(etl, """
            SELECT ri.ReturnID, ri.LineNumber, s.Code, ri.CurrentLocationID FROM ReturnItem ri
            JOIN ReferenceValue s ON s.ReferenceValueID = ri.ItemStatusID
            WHERE s.Code IN ('ApprovedForRestock', 'ApprovedForLiquidation', 'ApprovedForDisposal')
            ORDER BY ri.ApprovedAt LIMIT %s""", (a.complete,)):
        dest, mtype = EXIT_FOR[status]
        attempt(f"completed ({mtype.lower()})", recv, "sp_move_item", (rid, ln, src, locs[dest], mtype, "Simulated intraday exit"))

    # 5. Manager settles approved vendor claims (vendor cash revenue).
    for claim_id, requested in q(etl, """SELECT c.ClaimID, c.RequestedAmount FROM VendorClaim c
                                         JOIN ReferenceValue s ON s.ReferenceValueID = c.ClaimStatusID
                                         WHERE s.Code = 'Approved' ORDER BY c.SubmittedAt LIMIT %s""", (a.settle,)):
        attempt("claims settled", mgr, "sp_settle_claim", (claim_id, (requested * Decimal("0.85")).quantize(Decimal("0.01"))))

    for c in (etl, recv, insp, mgr):
        c.close()
    print("Simulated intraday ODS activity (through the controlled procedures):")
    for k, v in done.items():
        print(f"  {k:28s} {v}")
    if errors:
        print("Rejected by business rules (expected occasionally):")
        for k, v in errors.most_common(5):
            print(f"  {v} x {k}")


if __name__ == "__main__":
    main()
