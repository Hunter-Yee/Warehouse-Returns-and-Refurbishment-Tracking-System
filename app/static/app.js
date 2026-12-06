// Metadata-driven Warehouse Returns & Refurbishment GUI
// All indicator options, workflow transitions, and form validations are loaded
// dynamically from the ODS via the Application Service.

// REGISTER_RETURN metadata fields that belong to the return header (one per return);
// every other REGISTER_RETURN field repeats per item line.
const INTAKE_HEADER_FIELDS = ["external_ref", "region"];

const state = {
  actingUser: null,
  users: [],
  indicators: [],
  indicatorsByDomain: {},
  lookups: { products: [], locations: [], technicians: [] },
  intakeMeta: { transition: null, fields: [] },
  intakeLinesCount: 1,
  dashboardFilter: { status: "", location: "", search: "", overdueOnly: false },
  grid: { page: 0, totalPages: 1, totalRows: 0, rows: [], loading: false },
  audit: { ref: "", line: null, page: 1, totalPages: 1, rows: [], entityFilter: "" },
  adminMeta: { transitions: [], entitlements: [] },
  currentDetail: null,
};

const $ = (sel) => document.querySelector(sel);
const $$ = (sel) => Array.from(document.querySelectorAll(sel));

function esc(v) {
  if (v === null || v === undefined) return "";
  return String(v)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;");
}

function showBanner(kind, title, detail, extra = "") {
  const stack = $("#banner-stack");
  const el = document.createElement("div");
  el.className = `banner ${kind}`;
  el.innerHTML = `
    <div>
      <strong>${esc(title)}</strong>: ${esc(detail)}
      ${extra ? `<div class="muted" style="margin-top:2px;">${esc(extra)}</div>` : ""}
    </div>
    <button class="btn btn-ghost btn-sm" type="button">✕</button>
  `;
  el.querySelector("button").addEventListener("click", () => el.remove());
  stack.prepend(el);
  if (kind === "success") {
    setTimeout(() => el.remove(), 6000);
  }
}

async function apiFetch(path, options = {}) {
  const headers = { ...(options.headers || {}) };
  if (state.actingUser) {
    headers["X-Acting-User"] = state.actingUser.LoginIdentifier;
  }
  if (options.body && !headers["Content-Type"]) {
    headers["Content-Type"] = "application/json";
  }
  const resp = await fetch(path, { ...options, headers });
  const data = await resp.json().catch(() => ({}));
  if (!resp.ok) {
    const err = data.detail || data;
    const errClass = err.errorClass || `HTTP_${resp.status}`;
    const msg = err.message || "Request failed";
    const action = err.callerAction || "";
    const errno = err.mysqlErrno ? `MySQL #${err.mysqlErrno}` : "";
    showBanner("error", `${errClass}${errno ? " (" + errno + ")" : ""}`, msg, action);
    throw new Error(msg);
  }
  if (Array.isArray(data.warnings) && data.warnings.length > 0) {
    data.warnings.forEach((w) => {
      showBanner("warning", `WARNING (${w.code || "51000"})`, w.message);
    });
  }
  return data;
}

// ---------------------------------------------------------------------------
// Initialization & Identity Switcher (Two Identities: wr_app_service + human)

async function init() {
  bindEvents();
  const [health, usersData] = await Promise.all([apiFetch("/api/health"), apiFetch("/api/users")]);
  $("#system-identity").textContent = health.systemIdentity || "wr_app_service";
  if (health.schemaBuild) {
    const b = health.schemaBuild;
    $("#build-info").textContent = `ODS (${health.database}) • Build ${b.ReleaseTag} @ ${b.CommitShort} • MySQL ${b.MySQLVersion}`;
  }

  state.users = usersData.users || [];
  const select = $("#acting-user-select");
  select.innerHTML = state.users
    .map((u) => `<option value="${esc(u.LoginIdentifier)}">${esc(u.DisplayName)} (${esc(u.Roles)})</option>`)
    .join("");

  const preferred = state.users.find((u) => u.Roles.includes("Manager")) || state.users[0];
  if (preferred) {
    select.value = preferred.LoginIdentifier;
    await setActingUser(preferred.LoginIdentifier);
  }
}

async function setActingUser(login) {
  state.actingUser = state.users.find((u) => u.LoginIdentifier === login) || null;
  $("#acting-role-badge").textContent = state.actingUser ? state.actingUser.Roles : "—";
  await refreshMetadataAndDashboard();
}

async function refreshMetadataAndDashboard() {
  const [ind, lookups, intakeWf] = await Promise.all([
    apiFetch("/api/metadata/indicators"),
    apiFetch("/api/metadata/lookups"),
    apiFetch("/api/metadata/workflow?entity=ReturnItem"),
  ]);

  state.indicators = ind.indicators || [];
  state.indicatorsByDomain = ind.byDomain || {};
  state.lookups = lookups;

  // Populate Status filter dynamically from Indicator/Value metadata
  const statusSelect = $("#filter-status");
  const curStatus = statusSelect.value;
  const statuses = (state.indicatorsByDomain.ItemStatus || []).filter(
    (s) => !["Restocked", "Liquidated", "Disposed"].includes(s.Code)
  );
  statusSelect.innerHTML =
    `<option value="">All Open Statuses</option>` +
    statuses.map((s) => `<option value="${esc(s.Code)}">${esc(s.Code)} — ${esc(s.Description)}</option>`).join("");
  statusSelect.value = curStatus;

  // Populate Location filter dynamically
  const locSelect = $("#filter-location");
  const curLoc = locSelect.value;
  locSelect.innerHTML =
    `<option value="">All Locations</option>` +
    (state.lookups.locations || [])
      .map((l) => `<option value="${esc(l.LocationCode)}">${esc(l.LocationCode)} (${esc(l.LocationType)})</option>`)
      .join("");
  locSelect.value = curLoc;

  // Build Intake form dynamically from REGISTER_RETURN metadata
  const regTransition = (intakeWf.transitions || []).find((t) => t.ActionCode === "REGISTER_RETURN") || null;
  const regFields = (intakeWf.fieldsByAction || {})["ReturnItem:REGISTER_RETURN"] || [];
  state.intakeMeta = { transition: regTransition, fields: regFields };
  renderDynamicIntakeForm();

  // Refresh Dashboard + Paged Grid (reset to page 1) + Admin Metadata if tab visible
  await Promise.all([loadDashboard(), resetAndLoadGrid()]);
  if ($("#tab-metadata").classList.contains("active")) {
    await loadMetadataTab();
  }
}

// ---------------------------------------------------------------------------
// Dashboard KPIs + Paged Drill-Down Grid (Smooth Scrolling)

async function loadDashboard() {
  const data = await apiFetch("/api/dashboard");
  const k = data.kpis || {};
  const cards = [
    { key: "open", label: "Total Open Items", val: k.TotalOpenItems, sub: "Click to show all open", filter: { status: "", overdueOnly: false } },
    { key: "await_insp", label: "Awaiting Inspection", val: k.AwaitingInspectionCount, sub: "Initial check queue", filter: { status: "AwaitingInspection", overdueOnly: false } },
    { key: "await_dec", label: "Awaiting Decision", val: k.AwaitingDecisionCount, sub: "Manager disposition", filter: { status: "AwaitingDecision", overdueOnly: false } },
    { key: "repair", label: "In Repair", val: k.InRepairCount, sub: "Approved or active repair", filter: { status: "InRepair", overdueOnly: false } },
    { key: "final_insp", label: "Post-Repair Check", val: k.AwaitingFinalInspectionCount, sub: "Awaiting final inspection", filter: { status: "AwaitingFinalInspection", overdueOnly: false } },
    { key: "overdue", label: "Overdue (>7 Days)", val: k.OverdueOpenCount, sub: "SLA delay drill-down", cls: "alert", filter: { status: "", overdueOnly: true } },
    { key: "recv_today", label: "Received Today", val: k.ReceivedTodayCount, sub: `${k.CompletedTodayCount ?? 0} completed today`, filter: null },
    { key: "wo_claims", label: "Active Orders / Claims", val: `${k.OpenWorkOrdersCount ?? 0} / ${k.OpenClaimsCount ?? 0}`, sub: "Open orders / claims", filter: null },
  ];

  if (k.IncludesFinancial === 1) {
    cards.push(
      { key: "fin_today", label: "Today Net Recovery", val: `$${Number(k.CompletedTodayNetRecovery || 0).toFixed(2)}`, sub: "Manager-only KPI", cls: "financial", filter: null },
      { key: "fin_pipe", label: "Open Pipeline Recovery", val: `$${Number(k.OpenPipelineEstRecovery || 0).toFixed(2)}`, sub: "Manager-only estimate", cls: "financial", filter: null }
    );
  }

  $("#kpi-grid").innerHTML = cards
    .map(
      (c) => `
      <button type="button" class="kpi-card ${c.cls || ""}" data-kpi="${c.key}" ${c.filter ? "" : "disabled"}>
        <div class="kpi-label">${esc(c.label)}</div>
        <div class="kpi-value">${esc(c.val ?? 0)}</div>
        <div class="kpi-sub">${esc(c.sub)}</div>
      </button>
    `
    )
    .join("");

  $$("#kpi-grid .kpi-card").forEach((btn, idx) => {
    const cfg = cards[idx];
    if (!cfg.filter) return;
    btn.addEventListener("click", async () => {
      $$("#kpi-grid .kpi-card").forEach((b) => b.classList.remove("active"));
      btn.classList.add("active");
      $("#filter-status").value = cfg.filter.status;
      $("#filter-overdue").checked = cfg.filter.overdueOnly;
      syncFiltersFromDom();
      await resetAndLoadGrid();
    });
  });
}

function syncFiltersFromDom() {
  state.dashboardFilter = {
    status: $("#filter-status").value,
    location: $("#filter-location").value,
    search: $("#filter-search").value.trim(),
    overdueOnly: $("#filter-overdue").checked,
  };
}

async function resetAndLoadGrid() {
  state.grid = { page: 0, totalPages: 1, totalRows: 0, rows: [], loading: false };
  $("#open-grid-body").innerHTML = "";
  await loadNextGridPage();
}

async function loadNextGridPage() {
  if (state.grid.loading) return;
  if (state.grid.page > 0 && state.grid.page >= state.grid.totalPages) return;

  state.grid.loading = true;
  const nextPage = state.grid.page + 1;
  const pageSize = Number($("#filter-pagesize").value || 25);
  $("#scroll-status").textContent = `Loading page ${nextPage} (${pageSize} rows)...`;

  const params = new URLSearchParams({
    page: String(nextPage),
    page_size: String(pageSize),
    overdue_only: state.dashboardFilter.overdueOnly ? "true" : "false",
  });
  if (state.dashboardFilter.status) params.set("status", state.dashboardFilter.status);
  if (state.dashboardFilter.location) params.set("location", state.dashboardFilter.location);
  if (state.dashboardFilter.search) params.set("search", state.dashboardFilter.search);

  try {
    const t0 = performance.now();
    const data = await apiFetch(`/api/items/open?${params.toString()}`);
    const elapsed = Math.round(performance.now() - t0);
    const s = data.summary || {};
    const rows = data.rows || [];

    state.grid.page = Number(s.Page || nextPage);
    state.grid.totalPages = Number(s.TotalPages || 1);
    state.grid.totalRows = Number(s.TotalRows || 0);
    state.grid.rows.push(...rows);

    appendGridRows(rows);
    $("#grid-stats").textContent = `Loaded ${state.grid.rows.length} of ${state.grid.totalRows} open rows • Page ${state.grid.page}/${state.grid.totalPages} (${elapsed} ms)`;

    if (state.grid.totalRows === 0) {
      $("#open-grid-body").innerHTML = `<tr><td colspan="10" class="empty-cell">No open items match the current filters.</td></tr>`;
      $("#scroll-status").textContent = "0 matching items.";
      $("#btn-load-more").classList.add("hidden");
    } else if (state.grid.page < state.grid.totalPages) {
      $("#scroll-status").textContent = `Scroll down for page ${state.grid.page + 1} of ${state.grid.totalPages}`;
      $("#btn-load-more").classList.remove("hidden");
    } else {
      $("#scroll-status").textContent = `All ${state.grid.totalRows} matching rows loaded.`;
      $("#btn-load-more").classList.add("hidden");
    }
  } finally {
    state.grid.loading = false;
  }
}

function statusChipClass(code) {
  if (["Restocked", "Liquidated", "Disposed"].includes(code)) return "terminal";
  if (["InRepair", "ApprovedForRepair", "AwaitingFinalInspection"].includes(code)) return "repair";
  if (["AwaitingInspection", "AwaitingDecision"].includes(code)) return "warn";
  return "";
}

function appendGridRows(rows) {
  const tbody = $("#open-grid-body");
  for (const r of rows) {
    const tr = document.createElement("tr");
    tr.innerHTML = `
      <td><strong>#${esc(r.ReturnID)}-${esc(r.LineNumber)}</strong></td>
      <td>${esc(r.ExternalReference)}</td>
      <td><code>${esc(r.SKU)}</code></td>
      <td>${esc(r.ProductDescription)}</td>
      <td>${r.SerialNumber ? `<code>${esc(r.SerialNumber)}</code>` : `<span class="muted">—</span>`}</td>
      <td><span class="status-chip ${statusChipClass(r.ItemStatus)}">${esc(r.ItemStatus)}</span></td>
      <td>${esc(r.LocationCode)}</td>
      <td>${esc(r.ReceivedAt)}</td>
      <td>${esc(r.DaysOpen)}d</td>
      <td><button type="button" class="btn btn-secondary btn-sm btn-open-item">Inspect / Act</button></td>
    `;
    tr.querySelector(".btn-open-item").addEventListener("click", () => openItemDrawer(r.ReturnID, r.LineNumber));
    tbody.appendChild(tr);
  }
}

// ---------------------------------------------------------------------------
// Dynamic Field Renderer (100% metadata-driven from WorkflowActionField + ReferenceValue)

function renderFieldControl(field, prefixId, valueOverride = null) {
  const val = valueOverride !== null ? valueOverride : field.DefaultValue || "";
  const reqMark = field.IsRequired ? " *" : "";
  let inputHtml = "";

  if (field.FieldType === "indicator") {
    const opts = state.indicatorsByDomain[field.IndicatorDomain] || [];
    inputHtml = `
      <select id="${prefixId}" data-field="${esc(field.FieldName)}" ${field.IsRequired ? "required" : ""}>
        <option value="">-- Select ${esc(field.FieldLabel)} --</option>
        ${opts.map((o) => `<option value="${esc(o.Code)}" ${val === o.Code ? "selected" : ""}>${esc(o.Code)} — ${esc(o.Description)}</option>`).join("")}
      </select>
    `;
  } else if (field.FieldType === "product") {
    const prods = state.lookups.products || [];
    inputHtml = `
      <select id="${prefixId}" data-field="${esc(field.FieldName)}" ${field.IsRequired ? "required" : ""}>
        <option value="">-- Select Product --</option>
        ${prods.map((p) => `<option value="${esc(p.SKU)}">${esc(p.SKU)} — ${esc(p.Description)} ${p.SerialRequired ? "(Serial req.)" : ""}</option>`).join("")}
      </select>
    `;
  } else if (field.FieldType === "location") {
    const locs = (state.lookups.locations || []).filter((l) => {
      if (!field.FilterCode) return true;
      if (field.FilterCode === "NON_EXIT") {
        return !["SaleableStock", "LiquidationExit", "DisposalExit"].includes(l.LocationType);
      }
      return l.LocationType === field.FilterCode;
    });
    const useCode = field.ActionCode === "REGISTER_RETURN";
    inputHtml = `
      <select id="${prefixId}" data-field="${esc(field.FieldName)}" ${field.IsRequired ? "required" : ""}>
        <option value="">-- Select Location --</option>
        ${locs
          .map((l) => {
            const optVal = useCode ? l.LocationCode : l.LocationID;
            const sel = String(val) === String(l.LocationCode) || String(val) === String(optVal) ? "selected" : "";
            return `<option value="${esc(optVal)}" ${sel}>${esc(l.LocationCode)} — ${esc(l.LocationName)} (${esc(l.LocationType)})</option>`;
          })
          .join("")}
      </select>
    `;
  } else if (field.FieldType === "user") {
    const techs = state.lookups.technicians || [];
    inputHtml = `
      <select id="${prefixId}" data-field="${esc(field.FieldName)}" ${field.IsRequired ? "required" : ""}>
        <option value="">-- Select Technician --</option>
        ${techs.map((t) => `<option value="${esc(t.UserID)}">${esc(t.DisplayName)} (${esc(t.LoginIdentifier)})</option>`).join("")}
      </select>
    `;
  } else if (field.FieldType === "textarea") {
    inputHtml = `<textarea id="${prefixId}" data-field="${esc(field.FieldName)}" rows="2" ${field.IsRequired ? "required" : ""} ${field.MaxLength ? `maxlength="${field.MaxLength}"` : ""}>${esc(val)}</textarea>`;
  } else if (field.FieldType === "number" || field.FieldType === "integer") {
    const step = field.FieldType === "integer" ? "1" : "0.01";
    const minAttr = field.MinValue !== null && field.MinValue !== undefined ? `min="${field.MinValue}"` : "";
    inputHtml = `<input id="${prefixId}" data-field="${esc(field.FieldName)}" type="number" step="${step}" ${minAttr} value="${esc(val)}" ${field.IsRequired ? "required" : ""}>`;
  } else {
    inputHtml = `<input id="${prefixId}" data-field="${esc(field.FieldName)}" type="text" value="${esc(val)}" ${field.IsRequired ? "required" : ""} ${field.MaxLength ? `maxlength="${field.MaxLength}"` : ""}>`;
  }

  return `
    <div class="field-group">
      <label for="${prefixId}">${esc(field.FieldLabel)}${reqMark}</label>
      ${inputHtml}
      ${field.HelpText ? `<span class="field-help">${esc(field.HelpText)}</span>` : ""}
      <span class="field-error hidden"></span>
    </div>
  `;
}

function validateAndCollectFields(containerEl, fields) {
  const collected = {};
  let valid = true;
  for (const field of fields) {
    const group = containerEl.querySelector(`[data-field="${field.FieldName}"]`)?.closest(".field-group");
    const input = containerEl.querySelector(`[data-field="${field.FieldName}"]`);
    const errEl = group?.querySelector(".field-error");
    if (!input) continue;

    const raw = input.value.trim();
    let msg = "";
    if (field.IsRequired && raw === "") {
      msg = `${field.FieldLabel} is required (metadata rule).`;
    } else if (raw !== "" && (field.FieldType === "number" || field.FieldType === "integer")) {
      const num = Number(raw);
      if (Number.isNaN(num)) msg = "Must be a valid number.";
      else if (field.MinValue !== null && field.MinValue !== undefined && num < Number(field.MinValue)) {
        msg = `Must be at least ${field.MinValue}.`;
      }
    } else if (raw !== "" && field.MaxLength && raw.length > Number(field.MaxLength)) {
      msg = `Max length is ${field.MaxLength} characters.`;
    }

    if (msg) {
      valid = false;
      if (errEl) {
        errEl.textContent = msg;
        errEl.classList.remove("hidden");
      }
    } else if (errEl) {
      errEl.textContent = "";
      errEl.classList.add("hidden");
    }

    if (raw === "") collected[field.FieldName] = null;
    else if (field.FieldType === "number" || field.FieldType === "integer" || field.FieldType === "user" || (field.FieldType === "location" && field.ActionCode !== "REGISTER_RETURN")) {
      collected[field.FieldName] = Number(raw);
    } else {
      collected[field.FieldName] = raw;
    }
  }
  return { valid, fields: collected };
}

// ---------------------------------------------------------------------------
// Dynamic Intake Tab

function renderDynamicIntakeForm() {
  const badge = $("#intake-meta-badge");
  const headerBox = $("#intake-header-fields");
  const linesBox = $("#intake-lines-container");
  const submitBtn = $("#dynamic-intake-form button[type='submit']");

  if (!state.intakeMeta.transition) {
    badge.textContent = `Role "${state.actingUser?.Roles || ""}" cannot register returns`;
    headerBox.innerHTML = `<p class="muted">Switch to a <strong>Receiving</strong> user (e.g., <code>wr_receiving01</code>) to enable return intake. Workflow metadata controls access automatically.</p>`;
    linesBox.innerHTML = "";
    submitBtn.disabled = true;
    return;
  }

  submitBtn.disabled = false;
  badge.textContent = `${state.intakeMeta.fields.length} metadata fields loaded (${state.intakeMeta.transition.ProcedureName})`;
  const headerFields = state.intakeMeta.fields.filter((f) => INTAKE_HEADER_FIELDS.includes(f.FieldName));
  headerBox.innerHTML = headerFields.map((f) => renderFieldControl(f, `intake-${f.FieldName}`)).join("");
  linesBox.innerHTML = "";
  state.intakeLinesCount = 0;
  addIntakeLine();
}

function addIntakeLine() {
  const lineFields = state.intakeMeta.fields.filter((f) => !INTAKE_HEADER_FIELDS.includes(f.FieldName));
  if (lineFields.length === 0) return;
  state.intakeLinesCount += 1;
  const idx = state.intakeLinesCount;
  const box = document.createElement("div");
  box.className = "line-box";
  box.innerHTML = `
    <div class="line-box-head">
      <span>Unit Line #${idx}</span>
      <button type="button" class="btn btn-ghost btn-sm btn-remove-line">Remove</button>
    </div>
    <div class="form-grid">
      ${lineFields.map((f) => renderFieldControl(f, `intake-line-${idx}-${f.FieldName}`)).join("")}
    </div>
  `;
  box.querySelector(".btn-remove-line").addEventListener("click", () => {
    if ($$("#intake-lines-container .line-box").length > 1) box.remove();
  });
  $("#intake-lines-container").appendChild(box);
}

async function submitIntakeForm(e) {
  e.preventDefault();
  const headerFields = state.intakeMeta.fields.filter((f) => INTAKE_HEADER_FIELDS.includes(f.FieldName));
  const lineFields = state.intakeMeta.fields.filter((f) => !INTAKE_HEADER_FIELDS.includes(f.FieldName));

  const headerRes = validateAndCollectFields($("#intake-header-fields"), headerFields);
  let allValid = headerRes.valid;
  const items = [];

  for (const box of $$("#intake-lines-container .line-box")) {
    const res = validateAndCollectFields(box, lineFields);
    if (!res.valid) allValid = false;
    items.push(res.fields);
  }
  if (!allValid) return;

  const data = await apiFetch("/api/workflow/execute", {
    method: "POST",
    body: JSON.stringify({
      entityName: "ReturnItem",
      actionCode: "REGISTER_RETURN",
      fields: { external_ref: headerRes.fields.external_ref, region: headerRes.fields.region, items },
    }),
  });
  const newId = data.resultSets?.[0]?.[0]?.ReturnID || "";
  showBanner("success", "Return Registered", `Created Return #${newId} (${headerRes.fields.external_ref}) via wr_app_service on behalf of ${state.actingUser.LoginIdentifier}.`);
  renderDynamicIntakeForm();
  await Promise.all([loadDashboard(), resetAndLoadGrid()]);
}

// ---------------------------------------------------------------------------
// Item Detail Drawer & Dynamic Workflow Actions

async function openItemDrawer(returnId, lineNumber) {
  const drawer = $("#item-drawer");
  drawer.classList.remove("hidden");
  $("#drawer-title").textContent = `Unit #${returnId}-${lineNumber}`;
  $("#drawer-subtitle").textContent = "Loading state and role-permitted workflow transitions...";
  $("#drawer-body").innerHTML = `<p class="muted">Loading...</p>`;

  const detail = await apiFetch(`/api/items/${returnId}/${lineNumber}`);
  state.currentDetail = detail;
  const item = detail.item;
  const activeWo = (detail.workOrders || []).find((w) => ["Open", "InProgress"].includes(w.WorkOrderStatus));
  const latestCompletedWo = (detail.workOrders || []).find((w) => w.WorkOrderStatus === "Completed");
  const claim = detail.claim;

  const [itemWf, woWf, claimWf] = await Promise.all([
    apiFetch(`/api/metadata/workflow?entity=ReturnItem&from_status=${encodeURIComponent(item.ItemStatus)}`),
    activeWo
      ? apiFetch(`/api/metadata/workflow?entity=WorkOrder&from_status=${encodeURIComponent(activeWo.WorkOrderStatus)}`)
      : item.ItemStatus === "ApprovedForRepair"
      ? apiFetch(`/api/metadata/workflow?entity=WorkOrder`)
      : Promise.resolve({ transitions: [], fieldsByAction: {} }),
    claim
      ? apiFetch(`/api/metadata/workflow?entity=VendorClaim&from_status=${encodeURIComponent(claim.ClaimStatus)}`)
      : !item.CompletionAt
      ? apiFetch(`/api/metadata/workflow?entity=VendorClaim`)
      : Promise.resolve({ transitions: [], fieldsByAction: {} }),
  ]);

  const transitions = [];
  for (const t of itemWf.transitions || []) {
    // Avoid duplicating START_REPAIR / COMPLETE_REPAIR if already shown from WorkOrder
    if (["START_REPAIR", "COMPLETE_REPAIR"].includes(t.ActionCode)) continue;
    transitions.push({ ...t, context: "ReturnItem" });
  }
  for (const t of woWf.transitions || []) {
    if (t.ActionCode === "ASSIGN_REPAIR" && (activeWo || item.ItemStatus !== "ApprovedForRepair")) continue;
    if (t.FromStatusCode && (!activeWo || t.FromStatusCode !== activeWo.WorkOrderStatus)) continue;
    transitions.push({ ...t, context: "WorkOrder" });
  }
  for (const t of claimWf.transitions || []) {
    if (t.ActionCode === "SUBMIT_CLAIM" && (claim || item.CompletionAt)) continue;
    if (t.FromStatusCode && (!claim || t.FromStatusCode !== claim.ClaimStatus)) continue;
    transitions.push({ ...t, context: "VendorClaim" });
  }

  const fieldsByAction = {
    ...(itemWf.fieldsByAction || {}),
    ...(woWf.fieldsByAction || {}),
    ...(claimWf.fieldsByAction || {}),
  };

  $("#drawer-subtitle").textContent = `${item.ExternalReference} • ${item.SKU} (${item.ProductDescription}) • Status: ${item.ItemStatus}`;

  const finHtml = detail.includesFinancial
    ? `
      <div class="kv-item"><span>Restock Est. Value</span><strong>${item.RestockEstimatedValue != null ? "$" + item.RestockEstimatedValue : "—"}</strong></div>
      <div class="kv-item"><span>Liquidation Proceeds</span><strong>${item.LiquidationProceeds != null ? "$" + item.LiquidationProceeds : "—"}</strong></div>
      <div class="kv-item"><span>Disposal Cost</span><strong>${item.DisposalCost != null ? "$" + item.DisposalCost : "—"}</strong></div>
    `
    : `<div class="kv-item"><span>Financial Values</span><strong>Redacted (Manager only)</strong></div>`;

  $("#drawer-body").innerHTML = `
    <div class="kv-grid">
      <div class="kv-item"><span>Status</span><strong>${esc(item.ItemStatus)}</strong></div>
      <div class="kv-item"><span>Location</span><strong>${esc(item.LocationCode)} (${esc(item.LocationName)})</strong></div>
      <div class="kv-item"><span>Serial Number</span><strong>${esc(item.SerialNumber || "—")}</strong></div>
      <div class="kv-item"><span>Return Reason</span><strong>${esc(item.ReturnReason)}</strong></div>
      <div class="kv-item"><span>Approved Outcome</span><strong>${esc(item.ApprovedOutcome || "—")}</strong></div>
      <div class="kv-item"><span>Completed At</span><strong>${esc(item.CompletionAt || "Open")}</strong></div>
      ${finHtml}
    </div>

    <h3>Permitted Workflow Actions (for ${esc(state.actingUser?.Roles)})</h3>
    <div id="drawer-action-bar" class="action-bar">
      ${
        transitions.length
          ? transitions
              .map(
                (t, i) =>
                  `<button type="button" class="btn btn-primary btn-sm btn-wf-action" data-idx="${i}">${esc(t.ActionLabel)}</button>`
              )
              .join("")
          : `<span class="muted">No workflow actions permitted for your role in status <strong>${esc(item.ItemStatus)}</strong>.</span>`
      }
      <button type="button" class="btn btn-secondary btn-sm" id="btn-jump-audit">Open Audit Trail</button>
    </div>

    <div id="drawer-dynamic-form-slot"></div>

    <h3>Inspections (${(detail.inspections || []).length})</h3>
    <div class="table-scroll compact-scroll" style="margin-bottom:14px;">
      <table class="data-table">
        <thead><tr><th>Type</th><th>Grade</th><th>Result</th><th>Order #</th><th>Inspector</th><th>Time</th><th>Notes</th></tr></thead>
        <tbody>
          ${
            (detail.inspections || []).length
              ? detail.inspections
                  .map(
                    (ins) => `<tr><td>${esc(ins.InspectionType)}</td><td>${esc(ins.ConditionGrade)}</td><td>${esc(ins.InspectionResult)}</td><td>${esc(ins.WorkOrderNumber || "—")}</td><td>${esc(ins.InspectorName)}</td><td>${esc(ins.InspectedAt)}</td><td>${esc(ins.Notes || "")}</td></tr>`
                  )
                  .join("")
              : `<tr><td colspan="7" class="empty-cell">No inspections recorded yet.</td></tr>`
          }
        </tbody>
      </table>
    </div>

    <h3>Work Orders (${(detail.workOrders || []).length})</h3>
    <div class="table-scroll compact-scroll" style="margin-bottom:14px;">
      <table class="data-table">
        <thead><tr><th>Order #</th><th>Status</th><th>Technician</th><th>Created</th><th>Completed</th><th>Details</th></tr></thead>
        <tbody>
          ${
            (detail.workOrders || []).length
              ? detail.workOrders
                  .map(
                    (w) => `<tr><td>#${esc(w.WorkOrderNumber)}</td><td>${esc(w.WorkOrderStatus)}</td><td>${esc(w.TechnicianName)}</td><td>${esc(w.CreatedAt)}</td><td>${esc(w.CompletedAt || "—")}</td><td>${esc(w.WorkDetails || "")}</td></tr>`
                  )
                  .join("")
              : `<tr><td colspan="6" class="empty-cell">No work orders.</td></tr>`
          }
        </tbody>
      </table>
    </div>

    <h3>Vendor Claim</h3>
    <p class="muted">${
      claim
        ? `Claim #${esc(claim.ClaimID)} • ${esc(claim.VendorName)} • Status: <strong>${esc(claim.ClaimStatus)}</strong>${detail.includesFinancial ? ` • Requested: $${claim.RequestedAmount}${claim.SettlementAmount != null ? ` • Settled: $${claim.SettlementAmount}` : ""}` : ""}`
        : "No vendor claim submitted."
    }</p>
  `;

  $("#btn-jump-audit").addEventListener("click", async () => {
    drawer.classList.add("hidden");
    activateTab("audit");
    $("#audit-ref-input").value = item.ExternalReference;
    $("#audit-line-input").value = item.LineNumber;
    await queryItemAudit(1);
  });

  $$("#drawer-action-bar .btn-wf-action").forEach((btn) => {
    btn.addEventListener("click", () => {
      const tr = transitions[Number(btn.dataset.idx)];
      const actionFields = fieldsByAction[`${tr.EntityName}:${tr.ActionCode}`] || [];
      renderDrawerActionForm(tr, actionFields, { item, activeWo, latestCompletedWo, claim });
    });
  });
}

function renderDrawerActionForm(transition, fields, ctx) {
  const slot = $("#drawer-dynamic-form-slot");
  const defaultOrder = ctx.latestCompletedWo?.WorkOrderNumber || ctx.activeWo?.WorkOrderNumber || null;

  slot.innerHTML = `
    <form id="drawer-action-form" class="dynamic-action-box" novalidate>
      <div class="line-box-head">
        <span>${esc(transition.ActionLabel)} (<code>${esc(transition.ProcedureName)}</code>)</span>
        <button type="button" class="btn btn-ghost btn-sm" id="cancel-action-form">Cancel</button>
      </div>
      <div class="form-grid">
        ${
          fields.length
            ? fields
                .map((f) =>
                  renderFieldControl(
                    { ...f, ActionCode: transition.ActionCode },
                    `act-${f.FieldName}`,
                    f.FieldName === "order_number" && defaultOrder ? String(defaultOrder) : null
                  )
                )
                .join("")
            : `<p class="muted">No additional parameters required. Click Execute to perform this transition.</p>`
        }
      </div>
      <div class="form-actions">
        <button type="submit" class="btn btn-primary btn-sm">Execute ${esc(transition.ActionLabel)}</button>
      </div>
    </form>
  `;

  $("#cancel-action-form").addEventListener("click", () => (slot.innerHTML = ""));
  $("#drawer-action-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const res = validateAndCollectFields(slot, fields);
    if (!res.valid) return;

    await apiFetch("/api/workflow/execute", {
      method: "POST",
      body: JSON.stringify({
        entityName: transition.EntityName,
        actionCode: transition.ActionCode,
        returnId: ctx.item.ReturnID,
        lineNumber: ctx.item.LineNumber,
        workOrderNumber: ctx.activeWo?.WorkOrderNumber || ctx.latestCompletedWo?.WorkOrderNumber || null,
        claimId: ctx.claim?.ClaimID || null,
        sourceLocationId: ctx.item.CurrentLocationID,
        fields: res.fields,
      }),
    });

    showBanner("success", "Workflow Action Committed", `${transition.ActionLabel} completed for Unit #${ctx.item.ReturnID}-${ctx.item.LineNumber}.`);
    await Promise.all([loadDashboard(), resetAndLoadGrid(), openItemDrawer(ctx.item.ReturnID, ctx.item.LineNumber)]);
  });
}

// ---------------------------------------------------------------------------
// Audit Trail & As-Of Snapshot Tab

async function queryItemAudit(page = 1) {
  const ref = $("#audit-ref-input").value.trim();
  if (!ref) return;
  const lineRaw = $("#audit-line-input").value.trim();
  const line = lineRaw ? Number(lineRaw) : null;

  const params = new URLSearchParams({ external_ref: ref, page: String(page), page_size: "25" });
  if (line) params.set("line_number", String(line));

  const data = await apiFetch(`/api/audit/item?${params.toString()}`);
  const s = data.summary || {};
  const rows = data.rows || [];

  state.audit = {
    ref,
    line,
    page: Number(s.Page || 1),
    totalPages: Number(s.TotalPages || 1),
    rows,
    entityFilter: $("#audit-entity-filter").value,
  };

  $("#audit-redaction-badge").textContent =
    s.IncludesFinancial === 1 ? "Manager view (Unredacted financial amounts)" : "Administrator view (Financial amounts redacted)";

  const pager = $("#audit-pager-bar");
  pager.classList.remove("hidden");
  $("#audit-pager-info").textContent = `Return ${s.ExternalReference} • ${s.TotalRows ?? 0} total attribute events • Page ${s.Page ?? 1} of ${s.TotalPages ?? 1}`;
  $("#audit-prev-btn").disabled = state.audit.page <= 1;
  $("#audit-next-btn").disabled = state.audit.page >= state.audit.totalPages;

  // Populate As-Of timestamp jump list from observed events
  const times = Array.from(new Set(rows.map((r) => r.EventAt))).filter(Boolean);
  $("#asof-preset-events").innerHTML =
    `<option value="">Jump to recorded event timestamp...</option>` +
    times.map((t) => `<option value="${esc(t)}">${esc(t)}</option>`).join("");

  renderAuditGridRows();
}

function renderAuditGridRows() {
  const entityFilter = $("#audit-entity-filter").value;
  const rows = state.audit.rows.filter((r) => !entityFilter || r.Entity === entityFilter);
  const tbody = $("#audit-grid-body");

  if (!rows.length) {
    tbody.innerHTML = `<tr><td colspan="9" class="empty-cell">No changes found for ${esc(state.audit.ref)}${entityFilter ? " in entity " + esc(entityFilter) : ""}.</td></tr>`;
    return;
  }

  tbody.innerHTML = rows
    .map(
      (r) => `
      <tr>
        <td><code>${esc(r.EventAt)}</code></td>
        <td>${esc(r.LineNumber)}</td>
        <td><strong>${esc(r.Entity)}</strong><div class="muted">${esc(r.EntityKey)}</div></td>
        <td>${esc(r.EventType)}</td>
        <td><code>${esc(r.AttributeName)}</code></td>
        <td><span class="muted">${esc(r.OldValue ?? "(none)")}</span> → <strong>${esc(r.NewValue ?? "(none)")}</strong></td>
        <td>${esc(r.ChangedBy)}</td>
        <td><code>${esc(r.ActingSystemLogin)}</code> / ${esc(r.ChangeSource)}</td>
        <td>${esc(r.BusinessAction || "—")}</td>
      </tr>
    `
    )
    .join("");
}

async function loadAsOfSnapshot() {
  const ref = $("#audit-ref-input").value.trim();
  if (!ref) {
    showBanner("warning", "Missing Reference", "Enter an External Reference first to reconstruct an As-Of snapshot.");
    return;
  }
  const lineRaw = $("#audit-line-input").value.trim();
  const asOf = $("#asof-timestamp").value.trim();
  const params = new URLSearchParams({ external_ref: ref });
  if (lineRaw) params.set("line_number", lineRaw);
  if (asOf) params.set("as_of", asOf);

  const data = await apiFetch(`/api/audit/snapshot?${params.toString()}`);
  const box = $("#asof-results");
  const items = data.items || [];
  if (!items.length) {
    box.innerHTML = `<p class="muted">No item version existed at that timestamp (the return may have been registered later).</p>`;
    return;
  }

  box.innerHTML = items
    .map(
      (it) => `
      <div class="line-box">
        <div class="line-box-head">
          <span>Unit #${esc(it.ReturnID)}-${esc(it.LineNumber)} (${esc(it.SKU)}) — Snapshot As Of <code>${esc(it.AsOfTimestamp)}</code></span>
          <span class="badge-muted">Valid: ${esc(it.ValidFrom)} → ${esc(it.ValidTo)}</span>
        </div>
        <div class="kv-grid">
          <div class="kv-item"><span>Status</span><strong>${esc(it.ItemStatus)}</strong></div>
          <div class="kv-item"><span>Location</span><strong>${esc(it.LocationCode)}</strong></div>
          <div class="kv-item"><span>Approved Outcome</span><strong>${esc(it.ApprovedOutcome || "—")}</strong></div>
          <div class="kv-item"><span>Completed At</span><strong>${esc(it.CompletionAt || "Open")}</strong></div>
          <div class="kv-item"><span>Human / System</span><strong>${esc(it.ChangedByLogin)} via ${esc(it.ActingSystemLogin)} (${esc(it.ChangeSource)})</strong></div>
          ${
            it.IncludesFinancial === 1
              ? `<div class="kv-item"><span>Restock / Liq / Disp</span><strong>${it.RestockEstimatedValue ?? "—"} / ${it.LiquidationProceeds ?? "—"} / ${it.DisposalCost ?? "—"}</strong></div>`
              : `<div class="kv-item"><span>Financials</span><strong>Redacted</strong></div>`
          }
        </div>
      </div>
    `
    )
    .join("");
}

async function loadMasterAudit() {
  const entity = $("#master-entity-filter").value;
  const params = new URLSearchParams({ page: "1", page_size: "50" });
  if (entity) params.set("entity", entity);
  const data = await apiFetch(`/api/audit/master?${params.toString()}`);
  const rows = data.rows || [];
  const tbody = $("#master-audit-body");
  if (!rows.length) {
    tbody.innerHTML = `<tr><td colspan="8" class="empty-cell">No master data changes recorded.</td></tr>`;
    return;
  }
  tbody.innerHTML = rows
    .map(
      (r) => `
      <tr>
        <td><code>${esc(r.EventAt)}</code></td>
        <td><strong>${esc(r.Entity)}</strong></td>
        <td>${esc(r.EntityKey)}</td>
        <td>${esc(r.EventType)}</td>
        <td><code>${esc(r.AttributeName)}</code></td>
        <td><span class="muted">${esc(r.OldValue ?? "(none)")}</span> → <strong>${esc(r.NewValue ?? "(none)")}</strong></td>
        <td>${esc(r.ChangedBy)}</td>
        <td><code>${esc(r.ActingSystemLogin)}</code> / ${esc(r.ChangeSource)}</td>
      </tr>
    `
    )
    .join("");
}

// ---------------------------------------------------------------------------
// Metadata & Entitlements Tab

async function loadMetadataTab() {
  $("#indicator-catalog-body").innerHTML = state.indicators
    .map(
      (r) => `<tr><td><strong>${esc(r.Domain)}</strong></td><td>${esc(r.DisplayOrder)}</td><td><code>${esc(r.Code)}</code></td><td>${esc(r.Description)}</td></tr>`
    )
    .join("");

  const meta = await apiFetch("/api/admin/metadata");
  state.adminMeta = meta;
  renderEntitlements();
  renderWorkflowRules();
}

function renderEntitlements() {
  const roleFilter = $("#entitlement-role-filter").value;
  const rows = (state.adminMeta.entitlements || []).filter((r) => !roleFilter || r.RoleCode === roleFilter);
  $("#entitlement-table-body").innerHTML = rows
    .map(
      (r) => `<tr><td><strong>${esc(r.RoleCode)}</strong></td><td>${esc(r.AssetType)}</td><td><code>${esc(r.AssetName)}</code></td><td>${esc(r.PrivilegeList)}</td><td>${esc(r.ColumnScope || "Full")}</td></tr>`
    )
    .join("");
}

function renderWorkflowRules() {
  const isAdmin = state.actingUser?.Roles?.includes("Administrator");
  $("#workflow-rules-body").innerHTML = (state.adminMeta.transitions || [])
    .map(
      (t) => `
      <tr>
        <td>${esc(t.EntityName)}</td>
        <td><code>${esc(t.ActionCode)}</code></td>
        <td>${esc(t.ActionLabel)}</td>
        <td>${esc(t.FromStatusCode || "(create)")} → <strong>${esc(t.ToStatusCode)}</strong></td>
        <td>${esc(t.RequiredRoleCode)}</td>
        <td><code>${esc(t.ProcedureName)}</code></td>
        <td>
          <button type="button" class="btn btn-sm ${t.IsActive ? "btn-secondary" : "btn-danger"} btn-toggle-wf"
            data-id="${t.TransitionID}" data-active="${t.IsActive}" ${isAdmin ? "" : "disabled"}>
            ${t.IsActive ? "Active" : "Disabled"}
          </button>
        </td>
      </tr>
    `
    )
    .join("");

  $$(".btn-toggle-wf").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const id = Number(btn.dataset.id);
      const next = btn.dataset.active !== "1";
      await apiFetch(`/api/admin/workflow-transitions/${id}`, {
        method: "PATCH",
        body: JSON.stringify({ isActive: next }),
      });
      showBanner("success", "Workflow Rule Updated", `Transition #${id} is now ${next ? "Active" : "Disabled"}.`);
      await refreshMetadataAndDashboard();
      await loadMetadataTab();
    });
  });
}

// ---------------------------------------------------------------------------
// Events & Tab Switching

function activateTab(tabName) {
  $$(".tab").forEach((t) => t.classList.toggle("active", t.dataset.tab === tabName));
  $$(".tab-panel").forEach((p) => p.classList.toggle("active", p.id === `tab-${tabName}`));
}

function bindEvents() {
  $$(".tab").forEach((btn) => {
    btn.addEventListener("click", async () => {
      activateTab(btn.dataset.tab);
      if (btn.dataset.tab === "metadata") await loadMetadataTab();
    });
  });

  $$(".subtab").forEach((btn) => {
    btn.addEventListener("click", () => {
      $$(".subtab").forEach((b) => b.classList.toggle("active", b === btn));
      $$(".subtab-panel").forEach((p) => p.classList.toggle("active", p.id === `subtab-${btn.dataset.subtab}`));
    });
  });

  $("#acting-user-select").addEventListener("change", (e) => setActingUser(e.target.value));
  $("#btn-refresh-dashboard").addEventListener("click", () => Promise.all([loadDashboard(), resetAndLoadGrid()]));
  $("#btn-apply-filters").addEventListener("click", () => {
    syncFiltersFromDom();
    resetAndLoadGrid();
  });
  $("#btn-clear-filters").addEventListener("click", () => {
    $("#filter-status").value = "";
    $("#filter-location").value = "";
    $("#filter-search").value = "";
    $("#filter-overdue").checked = false;
    $$("#kpi-grid .kpi-card").forEach((b) => b.classList.remove("active"));
    syncFiltersFromDom();
    resetAndLoadGrid();
  });
  $("#filter-pagesize").addEventListener("change", resetAndLoadGrid);
  $("#btn-load-more").addEventListener("click", loadNextGridPage);

  // Smooth paged loading as the user scrolls inside #open-grid-scroll
  const observer = new IntersectionObserver(
    (entries) => {
      if (entries.some((e) => e.isIntersecting) && state.grid.page > 0 && state.grid.page < state.grid.totalPages) {
        loadNextGridPage();
      }
    },
    { root: $("#open-grid-scroll"), threshold: 0.1 }
  );
  observer.observe($("#scroll-sentinel"));

  $("#btn-add-intake-line").addEventListener("click", addIntakeLine);
  $("#dynamic-intake-form").addEventListener("submit", submitIntakeForm);

  $("#audit-search-form").addEventListener("submit", (e) => {
    e.preventDefault();
    queryItemAudit(1);
  });
  $("#audit-entity-filter").addEventListener("change", renderAuditGridRows);
  $("#audit-prev-btn").addEventListener("click", () => queryItemAudit(Math.max(1, state.audit.page - 1)));
  $("#audit-next-btn").addEventListener("click", () => queryItemAudit(state.audit.page + 1));
  $("#asof-preset-events").addEventListener("change", (e) => {
    if (e.target.value) $("#asof-timestamp").value = e.target.value;
  });
  $("#btn-load-asof").addEventListener("click", loadAsOfSnapshot);
  $("#btn-load-master").addEventListener("click", loadMasterAudit);

  $("#entitlement-role-filter").addEventListener("change", renderEntitlements);
  $("#admin-add-reason-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    await apiFetch("/api/admin/return-reasons", {
      method: "POST",
      body: JSON.stringify({
        code: $("#new-reason-code").value.trim(),
        description: $("#new-reason-desc").value.trim(),
        displayOrder: Number($("#new-reason-order").value || 99),
      }),
    });
    showBanner("success", "ReturnReason Added", "Inserted new Indicator/Value row; all combo boxes updated immediately.");
    $("#new-reason-code").value = "";
    $("#new-reason-desc").value = "";
    await refreshMetadataAndDashboard();
  });

  $("#drawer-close").addEventListener("click", () => $("#item-drawer").classList.add("hidden"));
  $("#drawer-backdrop").addEventListener("click", () => $("#item-drawer").classList.add("hidden"));
}

init().catch((err) => showBanner("error", "STARTUP_ERROR", err.message));
