-- Data warehouse schema (DuckDB: columnar, compressed storage). Star schema fed from the
-- MySQL ODS by warehouse/etl.py with intraday, watermark-based incremental sweeps.
-- Idempotent: safe to run on an existing warehouse file.
--
-- Grain and keys
--   fact_return_item   one row per returned unit (ReturnID, LineNumber): an accumulating
--                      snapshot, upserted every time any of its source rows change.
--   fact_sales_monthly one row per product per calendar month.
--   dim_*              conformed dimensions; surrogate key = ODS id (stable natural key)
--                      except dim_date (yyyymmdd) and the 'Unassigned' region member (0).
--   etl_watermark      per-source high watermark on <Table>History.ValidFrom.
--   etl_batch          one row per sweep: window, rows extracted/upserted/deleted, status.

CREATE SCHEMA IF NOT EXISTS dw;

CREATE TABLE IF NOT EXISTS dw.dim_date (
    date_key        INTEGER PRIMARY KEY,      -- yyyymmdd
    full_date       DATE NOT NULL,
    year            INTEGER NOT NULL,
    quarter         INTEGER NOT NULL,
    quarter_label   VARCHAR NOT NULL,         -- e.g. 2026-Q4
    month           INTEGER NOT NULL,
    month_label     VARCHAR NOT NULL,         -- e.g. 2026-12
    month_name      VARCHAR NOT NULL,
    day_of_week     VARCHAR NOT NULL,
    is_weekend      BOOLEAN NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.dim_region (
    region_key      INTEGER PRIMARY KEY,      -- ODS ReferenceValueID (Domain 'Region'); 0 = Unassigned
    region_code     VARCHAR NOT NULL,
    region_name     VARCHAR NOT NULL,
    is_active       BOOLEAN NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.dim_vendor (
    vendor_key      INTEGER PRIMARY KEY,      -- ODS VendorID
    vendor_name     VARCHAR NOT NULL,
    is_active       BOOLEAN NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.dim_product (
    product_key     INTEGER PRIMARY KEY,      -- ODS ProductID
    sku             VARCHAR NOT NULL,
    description     VARCHAR NOT NULL,
    vendor_key      INTEGER NOT NULL,
    serial_required BOOLEAN NOT NULL,
    is_active       BOOLEAN NOT NULL
);

-- Every ODS indicator/value code (statuses, outcomes, reasons, grades, claim states...).
CREATE TABLE IF NOT EXISTS dw.dim_code (
    code_key        INTEGER PRIMARY KEY,      -- ODS ReferenceValueID
    domain          VARCHAR NOT NULL,
    code            VARCHAR NOT NULL,
    description     VARCHAR NOT NULL,
    is_active       BOOLEAN NOT NULL
);

CREATE TABLE IF NOT EXISTS dw.fact_return_item (
    return_id              INTEGER NOT NULL,
    line_number            SMALLINT NOT NULL,
    external_reference     VARCHAR NOT NULL,
    region_key             INTEGER NOT NULL,   -- 0 = Unassigned
    product_key            INTEGER NOT NULL,
    vendor_key             INTEGER NOT NULL,
    reason_key             INTEGER NOT NULL,
    status_key             INTEGER NOT NULL,
    outcome_key            INTEGER,            -- approved disposition, NULL until approved
    claim_status_key       INTEGER,            -- NULL = no vendor claim
    received_date_key      INTEGER NOT NULL,
    approved_date_key      INTEGER,
    completion_date_key    INTEGER,            -- revenue/profit are reported in this quarter
    received_at            TIMESTAMP NOT NULL,
    completion_at          TIMESTAMP,
    is_complete            BOOLEAN NOT NULL,
    days_to_complete       INTEGER,
    work_order_count       SMALLINT NOT NULL,
    -- Money (same rules as the ODS view vw_item_recovery)
    restock_value          DECIMAL(12,2) NOT NULL,  -- estimated resale value of restocked units
    liquidation_proceeds   DECIMAL(12,2) NOT NULL,
    vendor_cash_received   DECIMAL(12,2) NOT NULL,  -- settled claims only
    labor_cost             DECIMAL(12,2) NOT NULL,
    parts_cost             DECIMAL(12,2) NOT NULL,
    disposal_cost          DECIMAL(12,2) NOT NULL,
    recovery_revenue       DECIMAL(12,2) NOT NULL,  -- restock + liquidation + vendor cash
    recovery_cost          DECIMAL(12,2) NOT NULL,  -- labor + parts + disposal
    net_recovery           DECIMAL(12,2) NOT NULL,  -- profit = revenue - cost
    -- Lineage
    source_changed_at      TIMESTAMP NOT NULL,      -- latest ODS ValidFrom that touched this unit
    dw_batch_id            INTEGER NOT NULL,
    dw_loaded_at           TIMESTAMP NOT NULL,
    PRIMARY KEY (return_id, line_number)
);

CREATE TABLE IF NOT EXISTS dw.fact_sales_monthly (
    product_key        INTEGER NOT NULL,
    month_date_key     INTEGER NOT NULL,       -- first day of month, yyyymmdd
    units_sold         INTEGER NOT NULL,
    source_reference   VARCHAR NOT NULL,
    source_changed_at  TIMESTAMP NOT NULL,
    dw_batch_id        INTEGER NOT NULL,
    dw_loaded_at       TIMESTAMP NOT NULL,
    PRIMARY KEY (product_key, month_date_key)
);

CREATE TABLE IF NOT EXISTS dw.etl_watermark (
    source_name        VARCHAR PRIMARY KEY,    -- e.g. 'return_item' (subject area)
    last_high_water    TIMESTAMP NOT NULL,     -- ODS UTC_TIMESTAMP(6) at the last successful sweep
    last_batch_id      INTEGER NOT NULL,
    updated_at         TIMESTAMP NOT NULL
);

CREATE SEQUENCE IF NOT EXISTS dw.seq_etl_batch START 1;

CREATE TABLE IF NOT EXISTS dw.etl_batch (
    batch_id           INTEGER PRIMARY KEY,
    sweep_type         VARCHAR NOT NULL,       -- INITIAL (no watermark yet) or INCREMENTAL
    started_at         TIMESTAMP NOT NULL,
    finished_at        TIMESTAMP,
    window_from        TIMESTAMP,              -- previous watermark minus lookback (exclusive)
    window_to          TIMESTAMP NOT NULL,     -- this sweep's high watermark (inclusive)
    lookback_seconds   INTEGER NOT NULL,
    items_extracted    INTEGER,
    items_upserted     INTEGER,
    items_deleted      INTEGER,
    sales_upserted     INTEGER,
    dims_reloaded      VARCHAR,
    status             VARCHAR NOT NULL,       -- RUNNING / SUCCEEDED / FAILED
    message            VARCHAR
);
