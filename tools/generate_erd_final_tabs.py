#!/usr/bin/env python3
"""Add the final-project tabs to the ERD (draw.io) and write their SVG exports.

  python3 tools/generate_erd_final_tabs.py

Tab 04  Metadata, region and app service  (MySQL ODS additions for the final project)
Tab 05  Data warehouse and reporting       (DuckDB warehouse star schema + reporting marts)

Uses the same shapes, colours and notation as tabs 01-03 (entity rectangles with PK/FK/UK
labels and type aliases, named relationship diamonds, endpoint cardinality 1/N, single line
= partial participation, double line = total). Idempotent: replaces its own two tabs and
leaves tabs 01-03 untouched. No third-party packages.
"""
from __future__ import annotations

import re
from pathlib import Path
from xml.sax.saxutils import escape

ROOT = Path(__file__).resolve().parent.parent
DRAWIO = ROOT / "docs" / "warehouse_returns_erd_v2_1.drawio"
SVG_OUT = {"metadata": ROOT / "docs" / "warehouse_returns_erd_v2_1_metadata.svg",
           "warehouse": ROOT / "docs" / "warehouse_returns_erd_v2_1_warehouse.svg"}

INK, MUTED, LINE, ROWLINE, ALT = "#142C3D", "#526575", "#526575", "#E2E9EE", "#F2F6F9"
HEAD = {"ods": "#18364B", "alias": "#7C8C99", "dw": "#1F5A55", "fact": "#0E3F3B", "rpt": "#4B3A78", "etl": "#6B4F1D"}
BASE = "rounded=0;whiteSpace=wrap;html=0;strokeWidth=1.6;fontFamily=Helvetica;spacingLeft=10;spacingRight=10;"
W, ROW, HDR = 600, 30, 44


def st_rect(fill, stroke, size=19, color=INK, bold=0):
    return f"shape=rect;{BASE}fillColor={fill};strokeColor={stroke};fontSize={size};fontColor={color};fontStyle={bold};align=center;verticalAlign=middle;"


def st_text(size, color=INK, style=0, align="left"):
    return f"shape=text;{BASE}fontSize={size};fontColor={color};fontStyle={style};align={align};verticalAlign=middle;fillColor=none;strokeColor=none;"


class Page:
    def __init__(self, pid, name, title, subtitle, width=2600):
        self.pid, self.name, self.width = pid, name, width
        self.cells: list[str] = []
        self.svg: list[str] = []
        self.n = 0
        self.height = 200
        self.boxes: dict[str, tuple] = {}
        self.text(title, 50, 25, 2500, 55, 36, INK, 1)
        self.text(subtitle, 50, 84, 2500, 48, 19, MUTED, 0)

    def nid(self, kind="n"):
        self.n += 1
        return f"{self.pid}_{kind}{self.n}"

    # ---- primitives (draw.io cell + matching SVG) ----
    def _cell(self, value, style, x, y, w, h, parent="1"):
        cid = self.nid()
        self.cells.append(f'<mxCell id="{cid}" value="{escape(value, {chr(34): "&quot;", chr(10): "&#10;"})}" style="{style}" '
                          f'vertex="1" parent="{parent}"><mxGeometry x="{x}" y="{y}" width="{w}" height="{h}" as="geometry" /></mxCell>')
        return cid

    def text(self, value, x, y, w, h, size, color=INK, bold=0, align="left", parent="1", ox=0, oy=0, italic=False):
        style_bits = bold | (2 if italic else 0)
        self._cell(value, st_text(size, color, style_bits, align), x, y, w, h, parent)
        ax, ay = ox + x, oy + y
        anchor = {"left": "start", "center": "middle", "right": "end"}[align]
        tx = ax + 10 if align == "left" else (ax + w / 2 if align == "center" else ax + w - 10)
        lines = value.split("\n")
        for i, line in enumerate(lines):
            ty = ay + h / 2 + size * 0.35 + (i - (len(lines) - 1) / 2) * size * 1.2
            self.svg.append(f'<text x="{tx:.1f}" y="{ty:.2f}" fill="{color}" font-family="Arial, Helvetica, sans-serif" '
                            f'font-size="{size}" text-anchor="{anchor}" font-weight="{700 if bold & 1 else 400}"'
                            f'{" font-style=\"italic\"" if italic else ""}>{escape(line)}</text>')
        self.height = max(self.height, ay + h)

    def rect(self, x, y, w, h, fill, stroke, parent="1", ox=0, oy=0, value="", size=19, color=INK, bold=0, dashed=False):
        style = st_rect(fill, stroke, size, color, bold) + ("dashed=1;" if dashed else "")
        cid = self._cell(value, style, x, y, w, h, parent)
        self.svg.append(f'<rect x="{ox + x}" y="{oy + y}" width="{w}" height="{h}" fill="{fill}" stroke="{stroke}" stroke-width="1.6"'
                        f'{" stroke-dasharray=\"8 5\"" if dashed else ""} />')
        if value:
            self.svg.append(f'<text x="{ox + x + w / 2:.1f}" y="{oy + y + h / 2 + size * 0.35:.2f}" fill="{color}" '
                            f'font-family="Arial, Helvetica, sans-serif" font-size="{size}" text-anchor="middle" '
                            f'font-weight="{700 if bold else 400}">{escape(value)}</text>')
        self.height = max(self.height, oy + y + h)
        return cid

    # ---- an entity: header + rows (key label, column, type) + optional note ----
    def entity(self, key, title, x, y, rows, note=None, head="ods", width=W, new_cols=()):
        note_h = 0 if not note else 22 * (note.count("\n") + 1) + 14
        h = HDR + ROW * len(rows) + note_h
        gid = self.nid("g")
        self.cells.append(f'<mxCell id="{gid}" value="" style="group;" vertex="1" parent="1">'
                          f'<mxGeometry x="{x}" y="{y}" width="{width}" height="{h}" as="geometry" /></mxCell>')
        double = head == "fact"
        self.rect(0, 0, width, h, "#FFFFFF", INK, gid, x, y)
        if double:
            self.rect(5, 5, width - 10, h - 10, "none", INK, gid, x, y)
        self.rect(0, 0, width, HDR, HEAD[head], HEAD[head], gid, x, y, title, 23, "#FFFFFF", 1)
        cw_key, cw_type = 85, 150
        for i, (k, col, typ) in enumerate(rows):
            ry = HDR + i * ROW
            self.rect(0, ry, width, ROW, ALT if i % 2 else "#FFFFFF", ROWLINE, gid, x, y)
            self.text(k, 5, ry, cw_key, ROW, 14, INK, 1, "center", gid, x, y)
            is_key = "PK" in k.split()
            self.text(col, cw_key + 5, ry, width - cw_key - cw_type - 10, ROW, 17, INK, 1 if is_key else 0, "left", gid, x, y,
                      italic=col in new_cols)
            self.text(typ, width - cw_type - 6, ry, cw_type, ROW, 15, MUTED, 0, "right", gid, x, y)
            if is_key:  # underline key attributes (notation: underline + PK)
                ux = x + cw_key + 15
                self.svg.append(f'<line x1="{ux}" y1="{y + ry + 23}" x2="{ux + len(col) * 9.2:.0f}" y2="{y + ry + 23}" '
                                f'stroke="{INK}" stroke-width="1.2" />')
        if note:
            self.text(note, 4, HDR + ROW * len(rows), width - 8, note_h, 15, MUTED, 0, "left", gid, x, y)
        self.boxes[key] = (gid, x, y, width, h)
        return gid

    # ---- relationship: diamond between two entities, endpoint labels ----
    def rel(self, name, a, b, card_a, card_b, dx, dy, total_a=False, total_b=False, logical=False,
            side_a="r", side_b="l", via_a=None, via_b=None):
        did = self.nid()
        dw, dh = 170, 90
        style = f"shape=rhombus;{BASE}fillColor=#FFFFFF;strokeColor={INK};fontSize=16;fontColor={INK};fontStyle=0;align=center;verticalAlign=middle;" + ("dashed=1;" if logical else "")
        self.cells.append(f'<mxCell id="{did}" value="{escape(name)}" style="{style}" vertex="1" parent="1">'
                          f'<mxGeometry x="{dx}" y="{dy}" width="{dw}" height="{dh}" as="geometry" /></mxCell>')
        cx, cy = dx + dw / 2, dy + dh / 2
        pts = f"{cx},{dy} {dx + dw},{cy} {cx},{dy + dh} {dx},{cy}"
        self.svg.append(f'<polygon points="{pts}" fill="#FFFFFF" stroke="{INK}" stroke-width="1.6"'
                        f'{" stroke-dasharray=\"8 5\"" if logical else ""} />')
        lines = name.split("\n")
        for i, line in enumerate(lines):
            self.svg.append(f'<text x="{cx}" y="{cy + 5.6 + (i - (len(lines) - 1) / 2) * 19:.1f}" fill="{INK}" '
                            f'font-family="Arial, Helvetica, sans-serif" font-size="16" text-anchor="middle">{escape(line)}</text>')
        for key, card, total, side, via, end in ((a, card_a, total_a, side_a, via_a, "a"), (b, card_b, total_b, side_b, via_b, "b")):
            gid, x, y, w, h = self.boxes[key]
            px, py = {"r": (x + w, y + h / 2), "l": (x, y + h / 2), "t": (x + w / 2, y), "b": (x + w / 2, y + h)}[side]
            if via is not None:
                px, py = via
            dpx, dpy = (cx, dy) if py < dy else ((cx, dy + dh) if py > dy + dh else ((dx, cy) if px < cx else (dx + dw, cy)))
            ex = f"exitX={(px - x) / w:.4f};exitY={(py - y) / h:.4f};exitPerimeter=0;"
            st = f"edgeStyle=none;rounded=0;html=0;startArrow=none;endArrow=none;strokeColor={LINE};strokeWidth=1.8;{ex}" \
                 + ("dashed=1;" if logical else "") + ("shape=link;" if total else "")
            eid = self.nid("e")
            self.cells.append(f'<mxCell id="{eid}" value="" style="{st}" edge="1" parent="1" source="{gid}" target="{did}">'
                              f'<mxGeometry relative="1" as="geometry" /></mxCell>')
            dash = ' stroke-dasharray="8 5"' if logical else ""
            if total:
                for off in (-2.5, 2.5):
                    ox, oy = (off, 0) if abs(px - dpx) < abs(py - dpy) else (0, off)
                    self.svg.insert(0, f'<polyline points="{px + ox},{py + oy} {dpx + ox},{dpy + oy}" fill="none" stroke="{LINE}" stroke-width="1.8"{dash} />')
            else:
                self.svg.insert(0, f'<polyline points="{px},{py} {dpx},{dpy}" fill="none" stroke="{LINE}" stroke-width="1.8"{dash} />')
            # endpoint label near the entity
            lx = px + (14 if side == "r" else -40 if side == "l" else 10)
            ly = py + (-34 if side in "rl" else (-36 if side == "t" else 6))
            if via is not None:  # label outside the entity edge the connector touches
                if abs(px - x) < 1:
                    lx, ly = px - 52, py - 34
                elif abs(px - (x + w)) < 1:
                    lx, ly = px + 14, py - 34
                else:
                    lx, ly = px + 10, py - 34
            self.text(f"{card} {'T' if total else 'P'}", lx, ly, 70, 28, 15, INK, 1, "left")

    def heading(self, value, y):
        self.text(value, 60, y, 2400, 45, 27, INK, 1)

    def xml(self):
        body = "\n".join(self.cells)
        return (f'<diagram id="{self.pid}" name="{escape(self.name)}">\n    <mxGraphModel dx="1500" dy="1000" grid="1" gridSize="10" '
                f'guides="1" tooltips="1" connect="1" arrows="1" fold="1" page="1" pageScale="1" pageWidth="{self.width}" '
                f'pageHeight="{int(self.height + 80)}" math="0" shadow="0" background="#FFFFFF">\n      <root>\n'
                f'        <mxCell id="0" />\n        <mxCell id="1" parent="0" />\n{body}\n      </root>\n    </mxGraphModel>\n  </diagram>')

    def svg_doc(self, desc):
        h = int(self.height + 80)
        return (f'<svg xmlns="http://www.w3.org/2000/svg" width="{self.width}" height="{h}" viewBox="0 0 {self.width} {h}" version="1.1">'
                f'<title>{escape(self.name)} | Warehouse Returns ERD</title><desc>{escape(desc)}</desc>'
                f'<rect x="0" y="0" width="{self.width}" height="{h}" fill="#FFFFFF" />' + "".join(self.svg) + "</svg>\n")


# ---------------------------------------------------------------------------
def tab_metadata() -> Page:
    p = Page("metadata", "04 Metadata, region and app service",
             "Metadata, region and app service (final project)",
             "MySQL ODS | 3 metadata tables + Return.RegionID | grey boxes repeat tab 02 entities (aliases, not new tables) | "
             "italics = column added for the final project | Rajdeep Villuri and Hunter Yee | December 2026")
    p.heading("Region captured at intake (feeds warehouse dim_region)", 150)
    p.entity("ret", "Return (final columns)", 70, 220, [
        ("PK", "ReturnID", "INT"), ("UK", "ExternalReference", "V100"), ("", "ReceivedAt", "TS"),
        ("FK U", "ReceivingUserID", "INT"), ("FK R", "RegionID", "INT NULL")],
        note="Same Return entity as tab 01. RegionID is new: ReferenceValue\nrow in domain 'Region'; NULL = not captured (legacy intake).",
        new_cols=("RegionID",))
    p.entity("rv", "ReferenceValue (alias of tab 02)", 1050, 220, [
        ("PK", "ReferenceValueID", "INT"), ("UK1", "Domain", "V32"), ("UK1", "Code", "V32"),
        ("", "Description", "V150"), ("", "DisplayOrder", "SMALLINT"), ("", "IsActive", "BOOL")],
        head="alias", note="INDICATOR / VALUE metadata. Domain 'Region' adds Northeast,\nSoutheast, Midwest, Southwest, West (55 seeded values).")
    p.entity("role", "Role (alias of tab 02)", 1900, 220, [
        ("PK", "RoleID", "INT"), ("UK", "RoleCode", "V32"), ("", "Description", "V150"), ("", "IsActive", "BOOL")], head="alias")
    p.rel("originates\nin", "ret", "rv", "N", "1", 770, 300)

    p.heading("Workflow metadata", 640)
    p.entity("wt", "WorkflowTransition", 70, 720, [
        ("PK", "TransitionID", "INT"), ("UK1", "EntityName", "V32"), ("UK1", "ActionCode", "V40"),
        ("", "ActionLabel", "V100"), ("FK R UK1", "FromStatusID", "INT NULL"), ("FK R UK1", "ToStatusID", "INT"),
        ("FK", "RequiredRoleID", "INT"), ("", "ProcedureName", "V64"), ("", "DisplayOrder", "SMALLINT"), ("", "IsActive", "BOOL")],
        note="FromStatusID NULL = entity creation (intake, assign, submit).\nEnforced by sp_internal_validate_transition in every procedure.")
    p.entity("waf", "WorkflowActionField", 1050, 720, [
        ("PK", "ActionFieldID", "INT"), ("UK1", "EntityName", "V32"), ("UK1", "ActionCode", "V40"),
        ("UK1", "FieldName", "V64"), ("", "FieldLabel", "V100"), ("", "FieldType", "V24"),
        ("", "IndicatorDomain", "V32 NULL"), ("", "FilterCode", "V40 NULL"), ("", "DefaultValue", "V100 NULL"),
        ("", "IsRequired", "BOOL"), ("", "MinValue", "MONEY NULL"), ("", "MaxLength", "INT NULL"),
        ("", "DisplayOrder", "SMALLINT"), ("", "HelpText", "V255 NULL"), ("", "IsActive", "BOOL")],
        note="One row per form field per action. IndicatorDomain names the\nReferenceValue domain that fills a drop-down (e.g. region -> Region).")
    p.entity("re", "RoleEntitlement", 1900, 720, [
        ("PK", "EntitlementID", "INT"), ("FK UK1", "RoleID", "INT"), ("UK1", "AssetType", "V24"),
        ("UK1", "AssetName", "V64"), ("", "PrivilegeList", "V64"), ("", "ColumnScope", "V150 NULL"), ("", "IsActive", "BOOL")],
        note="Entitlements as data: which role may use which\ntable/view/procedure (mirrors the SQL grants).")
    p.rel("moves\nstatus", "rv", "wt", "1", "N", 770, 560, side_a="b", side_b="t")
    p.rel("defines\nfields of", "wt", "waf", "1", "N", 770, 960, logical=True)
    p.rel("is entitled\nto", "role", "re", "1", "N", 2115, 530, side_a="b", side_b="t")
    p.entity("role2", "Role (alias of tab 02)", 70, 1290, [("PK", "RoleID", "INT"), ("UK", "RoleCode", "V32")], head="alias")
    p.rel("authorises", "role2", "wt", "1", "N", 790, 1150, side_a="r", side_b="b")
    p.text("Workflow metadata: the GUI generates its screens, action buttons and validations from these rows (no hard-coded forms).\n"
           "Dashed diamond = logical relationship matched on (EntityName, ActionCode); there is no SQL foreign key because one action\n"
           "can have several transitions (one per FromStatus). History: every table on this tab also has a <Table>History table (tab 03 pattern).",
           60, 1460, 2400, 80, 17, MUTED)
    return p


def tab_warehouse() -> Page:
    p = Page("warehouse", "05 Data warehouse and reporting",
             "Data warehouse and reporting (final project Part 2)",
             "DuckDB columnar storage | warehouse.duckdb (schema dw) loaded intraday from the MySQL ODS by warehouse/etl.py | "
             "reporting.duckdb (schema rpt) feeds Power BI | December 2026", width=2800)
    p.heading("Warehouse star schema: dw (one row per returned unit, upserted by each watermark sweep)", 150)
    p.entity("reg", "dim_region", 70, 220, [("PK", "region_key", "INT"), ("", "region_code", "VARCHAR"),
                                            ("", "region_name", "VARCHAR"), ("", "is_active", "BOOL")], head="dw",
             note="ReferenceValue domain 'Region' + member 0 'Unassigned'.")
    p.entity("date", "dim_date", 70, 560, [("PK", "date_key", "INT yyyymmdd"), ("", "full_date", "DATE"), ("", "year", "INT"),
                                           ("", "quarter", "INT"), ("", "quarter_label", "VARCHAR"), ("", "month", "INT"),
                                           ("", "month_label", "VARCHAR"), ("", "month_name", "VARCHAR"),
                                           ("", "day_of_week", "VARCHAR"), ("", "is_weekend", "BOOL")], head="dw",
             note="Role-playing: received / approved / completion dates.")
    p.entity("code", "dim_code", 70, 1100, [("PK", "code_key", "INT"), ("", "domain", "VARCHAR"), ("", "code", "VARCHAR"),
                                            ("", "description", "VARCHAR"), ("", "is_active", "BOOL")], head="dw",
             note="Every ODS indicator value. Role-playing: status, outcome,\nreason and claim status of a unit.")
    p.entity("fact", "fact_return_item", 1000, 220, [
        ("PK", "return_id", "INT"), ("PK", "line_number", "SMALLINT"), ("", "external_reference", "VARCHAR"),
        ("FK", "region_key", "INT"), ("FK", "product_key", "INT"), ("FK", "vendor_key", "INT"),
        ("FK", "reason_key", "INT"), ("FK", "status_key", "INT"), ("FK", "outcome_key", "INT NULL"),
        ("FK", "claim_status_key", "INT NULL"), ("FK", "received_date_key", "INT"), ("FK", "approved_date_key", "INT NULL"),
        ("FK", "completion_date_key", "INT NULL"), ("", "received_at", "TS"), ("", "completion_at", "TS NULL"),
        ("", "is_complete", "BOOL"), ("", "days_to_complete", "INT NULL"), ("", "work_order_count", "SMALLINT"),
        ("", "restock_value", "MONEY"), ("", "liquidation_proceeds", "MONEY"), ("", "vendor_cash_received", "MONEY"),
        ("", "labor_cost", "MONEY"), ("", "parts_cost", "MONEY"), ("", "disposal_cost", "MONEY"),
        ("", "recovery_revenue", "MONEY"), ("", "recovery_cost", "MONEY"), ("", "net_recovery", "MONEY"),
        ("", "source_changed_at", "TS"), ("FK", "dw_batch_id", "INT"), ("", "dw_loaded_at", "TS")],
        head="fact", width=640,
        note="Grain: one returned unit (ODS ReturnItem). Accumulating snapshot:\nupserted whenever ReturnItem, WorkOrder, VendorClaim or ReturnHeader\nhistory shows a change. revenue = restock + liquidation + vendor cash;\ncost = labor + parts + disposal; net_recovery = profit.")
    p.entity("prod", "dim_product", 1900, 220, [("PK", "product_key", "INT"), ("", "sku", "VARCHAR"), ("", "description", "VARCHAR"),
                                                ("FK", "vendor_key", "INT"), ("", "serial_required", "BOOL"), ("", "is_active", "BOOL")], head="dw")
    p.entity("vend", "dim_vendor", 1900, 620, [("PK", "vendor_key", "INT"), ("", "vendor_name", "VARCHAR"), ("", "is_active", "BOOL")], head="dw")
    p.entity("sales", "fact_sales_monthly", 1900, 900, [("PK FK", "product_key", "INT"), ("PK FK", "month_date_key", "INT"),
                                                        ("", "units_sold", "INT"), ("", "source_reference", "VARCHAR"),
                                                        ("", "source_changed_at", "TS"), ("FK", "dw_batch_id", "INT"),
                                                        ("", "dw_loaded_at", "TS")], head="fact",
             note="Grain: product x calendar month (ODS SalesSummary).")
    p.rel("region\nof", "reg", "fact", "1", "N", 760, 245, via_b=(1000, 290))
    p.rel("dated", "date", "fact", "1", "N", 760, 700, via_b=(1000, 790))
    p.rel("coded", "code", "fact", "1", "N", 760, 1130, via_b=(1000, 1160))
    p.rel("product\nof", "prod", "fact", "1", "N", 1700, 240, side_a="l", side_b="r", via_b=(1640, 285))
    p.rel("supplies", "vend", "prod", "1", "N", 2115, 500, side_a="t", side_b="b")
    p.rel("vendor\nof", "vend", "fact", "1", "N", 1700, 620, side_a="l", side_b="r", via_b=(1640, 665))
    p.rel("sold", "prod", "sales", "1", "N", 2560, 600, side_a="r", side_b="r", via_a=(2500, 320), via_b=(2500, 960))

    p.heading("ETL control (same file): watermark and batch log", 1500)
    p.entity("wm", "etl_watermark", 70, 1570, [("PK", "source_name", "VARCHAR"), ("", "last_high_water", "TS"),
                                               ("FK", "last_batch_id", "INT"), ("", "updated_at", "TS")], head="etl",
             note="last_high_water = ODS UTC_TIMESTAMP(6) of the last good sweep.\nNext window: (last_high_water - lookback, now].")
    p.entity("batch", "etl_batch", 1000, 1570, [
        ("PK", "batch_id", "INT"), ("", "sweep_type", "VARCHAR"), ("", "started_at", "TS"), ("", "finished_at", "TS NULL"),
        ("", "window_from", "TS"), ("", "window_to", "TS"), ("", "lookback_seconds", "INT"), ("", "items_extracted", "INT"),
        ("", "items_upserted", "INT"), ("", "items_deleted", "INT"), ("", "sales_upserted", "INT"),
        ("", "dims_reloaded", "VARCHAR"), ("", "status", "VARCHAR"), ("", "message", "VARCHAR")], head="etl", width=640,
        note="One row per sweep (INITIAL / INCREMENTAL); FAILED rows keep the\nwatermark unchanged. Facts carry dw_batch_id for lineage.")
    p.rel("last\nsweep", "batch", "wm", "1", "N", 760, 1580, side_a="l", side_b="r", via_a=(1000, 1640))

    y0 = 2140
    p.heading("Reporting database: rpt (reporting.duckdb, rebuilt from dw after every sweep; read by Power BI / report.py)", y0)
    marts = [
        ("quarterly_region_financials", [("", "year, quarter", "INT"), ("", "quarter_label", "VARCHAR"), ("", "region", "VARCHAR"),
                                         ("", "units_completed", "INT"), ("", "revenue", "MONEY"), ("", "cash_revenue", "MONEY"),
                                         ("", "restock_value", "MONEY"), ("", "cost", "MONEY"), ("", "profit", "MONEY"),
                                         ("", "margin_pct", "DECIMAL"), ("", "avg_days_to_complete", "DECIMAL")]),
        ("quarterly_company_financials", [("", "year, quarter", "INT"), ("", "quarter_label", "VARCHAR"), ("", "units_completed", "INT"),
                                          ("", "revenue, cost, profit", "MONEY"), ("", "margin_pct", "DECIMAL"),
                                          ("", "revenue_qoq_pct", "DECIMAL"), ("", "revenue_yoy_pct", "DECIMAL"),
                                          ("", "profit_yoy_pct", "DECIMAL")]),
        ("quarterly_outcome_mix", [("", "quarter_label", "VARCHAR"), ("", "region", "VARCHAR"), ("", "outcome", "VARCHAR"),
                                   ("", "units", "INT"), ("", "revenue, profit", "MONEY"), ("", "units_repaired", "INT")]),
        ("monthly_return_rate", [("", "month_label", "VARCHAR"), ("", "sku, description", "VARCHAR"), ("", "units_returned", "INT"),
                                 ("", "units_sold", "INT"), ("", "return_rate_pct", "DECIMAL")]),
        ("vendor_claim_recovery", [("", "quarter_label", "VARCHAR"), ("", "vendor_name", "VARCHAR"), ("", "claims", "INT"),
                                   ("", "claims_settled", "INT"), ("", "claims_open", "INT"), ("", "cash_recovered", "MONEY")]),
        ("open_pipeline", [("", "region", "VARCHAR"), ("", "item_status", "VARCHAR"), ("", "units", "INT"),
                           ("", "units_over_7_days", "INT")]),
        ("data_freshness", [("", "warehouse_batch_id", "INT"), ("", "sweep_type", "VARCHAR"), ("", "ods_high_watermark_utc", "TS"),
                            ("", "warehouse_loaded_at", "TS"), ("", "reporting_refreshed_at", "TS"), ("", "fact_rows", "INT")]),
    ]
    xs = [70, 900, 1730]
    y = y0 + 80
    for start in range(0, len(marts), 3):
        chunk = marts[start:start + 3]
        for col, (name, rows) in enumerate(chunk):
            p.entity(name, f"rpt.{name}", xs[col], y, rows, head="rpt", width=560)
        y += HDR + ROW * max(len(r) for _, r in chunk) + 50
    p.text("Marts are pre-aggregated, denormalised outputs (no keys or FKs): each is rebuilt in one transaction from the dw tables above.\n"
           "Power BI queries PB-01 ... PB-10 (warehouse/sql/powerbi_queries.sql) read only these tables.",
           60, y, 2400, 60, 17, MUTED)
    return p


def main() -> None:
    src = DRAWIO.read_text(encoding="utf-8")
    for pid in ("metadata", "warehouse"):  # idempotent: drop our previous tabs
        src = re.sub(rf'\s*<diagram id="{pid}".*?</diagram>', "", src, flags=re.S)
    pages = [(tab_metadata(), "MySQL ODS additions for the final project: Return.RegionID and the workflow / entitlement metadata tables."),
             (tab_warehouse(), "DuckDB warehouse star schema, ETL control tables and reporting marts.")]
    insert = "".join("\n  " + pg.xml() for pg, _ in pages)
    i = src.rindex("</mxfile>")
    DRAWIO.write_text(src[:i].rstrip() + insert + "\n" + src[i:], encoding="utf-8")
    for pg, desc in pages:
        SVG_OUT[pg.pid].write_text(pg.svg_doc(desc), encoding="utf-8")
        print(f"wrote tab '{pg.name}' and {SVG_OUT[pg.pid].relative_to(ROOT)}")


if __name__ == "__main__":
    main()
