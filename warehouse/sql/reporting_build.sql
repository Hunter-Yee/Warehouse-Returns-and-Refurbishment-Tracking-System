-- Reporting database (separate DuckDB file) = the Power BI serving layer.
-- Rebuilt from the warehouse after every intraday sweep by `etl.py run` / `etl.py refresh`.
-- The warehouse is attached READ ONLY as "wh". Every table is a pre-aggregated, flat,
-- BI-friendly mart; Power BI (simulated by warehouse/report.py) only reads these.
-- Runs inside one transaction, so a reader never sees a half-refreshed set.

CREATE SCHEMA IF NOT EXISTS rpt;

-- 1. Quarterly revenue and profit by region (the headline Power BI report).
--    Revenue/profit are recognised in the quarter the unit was COMPLETED.
CREATE OR REPLACE TABLE rpt.quarterly_region_financials AS
SELECT d.year, d.quarter, d.quarter_label,
       r.region_code AS region,
       COUNT(*)                                   AS units_completed,
       SUM(f.recovery_revenue)                    AS revenue,
       SUM(f.liquidation_proceeds + f.vendor_cash_received) AS cash_revenue,
       SUM(f.restock_value)                       AS restock_value,
       SUM(f.recovery_cost)                       AS cost,
       SUM(f.net_recovery)                        AS profit,
       ROUND(100.0 * SUM(f.net_recovery) / NULLIF(SUM(f.recovery_revenue), 0), 1) AS margin_pct,
       ROUND(AVG(f.days_to_complete), 1)          AS avg_days_to_complete
FROM wh.dw.fact_return_item f
JOIN wh.dw.dim_date d   ON d.date_key = f.completion_date_key
JOIN wh.dw.dim_region r ON r.region_key = f.region_key
WHERE f.is_complete
GROUP BY d.year, d.quarter, d.quarter_label, r.region_code;

-- 2. Same numbers rolled up to the company per quarter, with quarter-over-quarter and
--    year-over-year growth (window functions over the mart above).
CREATE OR REPLACE TABLE rpt.quarterly_company_financials AS
WITH q AS (
  SELECT year, quarter, quarter_label,
         SUM(units_completed) AS units_completed, SUM(revenue) AS revenue,
         SUM(cost) AS cost, SUM(profit) AS profit
  FROM rpt.quarterly_region_financials
  GROUP BY year, quarter, quarter_label
)
SELECT q.*,
       ROUND(100.0 * profit / NULLIF(revenue, 0), 1) AS margin_pct,
       ROUND(100.0 * (revenue / NULLIF(LAG(revenue) OVER (ORDER BY year, quarter), 0) - 1), 1) AS revenue_qoq_pct,
       ROUND(100.0 * (revenue / NULLIF(LAG(revenue, 4) OVER (ORDER BY year, quarter), 0) - 1), 1) AS revenue_yoy_pct,
       ROUND(100.0 * (profit / NULLIF(LAG(profit, 4) OVER (ORDER BY year, quarter), 0) - 1), 1) AS profit_yoy_pct
FROM q;

-- 3. Outcome mix by region and quarter (how units leave the warehouse).
CREATE OR REPLACE TABLE rpt.quarterly_outcome_mix AS
SELECT d.quarter_label, r.region_code AS region,
       COALESCE(o.code, 'Unknown') AS outcome,
       COUNT(*) AS units,
       SUM(f.recovery_revenue) AS revenue,
       SUM(f.net_recovery) AS profit,
       SUM(CASE WHEN f.work_order_count > 0 THEN 1 ELSE 0 END) AS units_repaired
FROM wh.dw.fact_return_item f
JOIN wh.dw.dim_date d   ON d.date_key = f.completion_date_key
JOIN wh.dw.dim_region r ON r.region_key = f.region_key
LEFT JOIN wh.dw.dim_code o ON o.code_key = f.outcome_key
WHERE f.is_complete
GROUP BY d.quarter_label, r.region_code, COALESCE(o.code, 'Unknown');

-- 4. Monthly return rate by product (returns received / units sold).
CREATE OR REPLACE TABLE rpt.monthly_return_rate AS
WITH returned AS (
  SELECT f.product_key, d.year * 10000 + d.month * 100 + 1 AS month_date_key, COUNT(*) AS units_returned
  FROM wh.dw.fact_return_item f
  JOIN wh.dw.dim_date d ON d.date_key = f.received_date_key
  GROUP BY f.product_key, d.year * 10000 + d.month * 100 + 1
)
SELECT md.month_label, p.sku, p.description,
       COALESCE(rt.units_returned, 0) AS units_returned,
       s.units_sold,
       ROUND(100.0 * COALESCE(rt.units_returned, 0) / NULLIF(s.units_sold, 0), 2) AS return_rate_pct
FROM wh.dw.fact_sales_monthly s
JOIN wh.dw.dim_product p ON p.product_key = s.product_key
JOIN wh.dw.dim_date md ON md.date_key = s.month_date_key
LEFT JOIN returned rt ON rt.product_key = s.product_key AND rt.month_date_key = s.month_date_key;

-- 5. Vendor claim recovery by vendor and quarter of receipt.
CREATE OR REPLACE TABLE rpt.vendor_claim_recovery AS
SELECT d.quarter_label, v.vendor_name,
       COUNT(*) AS claims,
       SUM(CASE WHEN c.code = 'Settled' THEN 1 ELSE 0 END) AS claims_settled,
       SUM(CASE WHEN c.code IN ('Submitted', 'Approved') THEN 1 ELSE 0 END) AS claims_open,
       SUM(f.vendor_cash_received) AS cash_recovered
FROM wh.dw.fact_return_item f
JOIN wh.dw.dim_date d ON d.date_key = f.received_date_key
JOIN wh.dw.dim_vendor v ON v.vendor_key = f.vendor_key
JOIN wh.dw.dim_code c ON c.code_key = f.claim_status_key
GROUP BY d.quarter_label, v.vendor_name;

-- 6. Open pipeline snapshot by region and status (what is still in the building).
CREATE OR REPLACE TABLE rpt.open_pipeline AS
SELECT r.region_code AS region, s.code AS item_status,
       COUNT(*) AS units,
       SUM(CASE WHEN f.received_at < (now() AT TIME ZONE 'UTC') - INTERVAL 7 DAY THEN 1 ELSE 0 END) AS units_over_7_days
FROM wh.dw.fact_return_item f
JOIN wh.dw.dim_region r ON r.region_key = f.region_key
JOIN wh.dw.dim_code s ON s.code_key = f.status_key
WHERE NOT f.is_complete
GROUP BY r.region_code, s.code;

-- 7. Freshness: which warehouse batch / ODS watermark these marts reflect.
CREATE OR REPLACE TABLE rpt.data_freshness AS
SELECT b.batch_id AS warehouse_batch_id, b.sweep_type, b.window_to AS ods_high_watermark_utc,
       b.finished_at AS warehouse_loaded_at, CAST(now() AT TIME ZONE 'UTC' AS TIMESTAMP) AS reporting_refreshed_at,
       (SELECT COUNT(*) FROM wh.dw.fact_return_item) AS fact_rows
FROM wh.dw.etl_batch b
WHERE b.status = 'SUCCEEDED'
ORDER BY b.batch_id DESC
LIMIT 1;
