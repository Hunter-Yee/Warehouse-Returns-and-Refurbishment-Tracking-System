# Warehouse Returns & Refurbishment — Application Service & Dynamic GUI

Part 1 of the Final Project (**ODS → App Service → GUI**), built with **FastAPI** and a zero-build **metadata-driven HTML/JS frontend**.

## Architecture Highlights
- **Two Identities (Principle 3A):** Connects to MySQL strictly as `wr_app_service` (`System ID`), and binds the human operator (`Acting On Behalf Of`) via `CALL sp_set_app_context(login, 'UI')` / `CALL sp_clear_app_context()` around every request.
- **Metadata-Driven UI (Principles 4 & 11):** Dropdowns, form fields, client/server validations, and role-permitted workflow buttons are generated dynamically from `ReferenceValue`, `WorkflowTransition`, and `WorkflowActionField`—no hard-coded status options or screen-by-screen forms.
- **Paged Drill-Down Grid:** Clicking KPI cards filters the open-items grid, which fetches 25 rows at a time via `sp_get_open_items_page` using smooth `IntersectionObserver` scroll-paging (never a full-table load).
- **Audit Trail & As-Of Snapshot Screen:** Queries `sp_get_item_audit_trail` (`vw_item_audit_trail`), enforces Manager vs. Administrator financial redaction, and reconstructs point-in-time entity states via `sp_get_item_as_of_snapshot`.

## Running Locally

1. Ensure your MySQL ODS database is built from the updated schema (`database/manifest.txt`) and `build/config.env` contains `DB_HOST`, `DB_PORT`, `DEMO_PASSWORD`, and `TARGET_DB` (or set `WR_DB_NAME` / `WR_APP_PASSWORD` environment variables).
2. Install Python dependencies:
   ```bash
   python3 -m pip install -r app/requirements.txt
   ```
3. Start the App Service from the repository root:
   ```bash
   python3 -m uvicorn app.main:app --host 127.0.0.1 --port 8000 --reload
   ```
4. Open `http://127.0.0.1:8000` in your browser.
