-- Simulated Power BI pull: the queries a Power BI dataset would issue against the
-- REPORTING database (reporting.duckdb, schema rpt). Run with:
--   python3 warehouse/report.py            (all)
--   python3 warehouse/report.py PB-01      (one)
-- Each query starts with "-- name: <id> | <title>". Read-only; never touches the ODS.

-- name: PB-01 | Quarterly revenue and profit by region
SELECT quarter_label AS quarter, region, units_completed AS units,
       revenue, cost, profit, margin_pct
FROM rpt.quarterly_region_financials
ORDER BY year, quarter, region;

-- name: PB-02 | Profit matrix: region x quarter (Power BI matrix visual)
PIVOT (SELECT region, quarter_label, profit FROM rpt.quarterly_region_financials)
ON quarter_label USING SUM(profit)
GROUP BY region
ORDER BY region;

-- name: PB-03 | Company quarterly trend with QoQ / YoY growth
SELECT quarter_label AS quarter, units_completed AS units, revenue, cost, profit, margin_pct,
       revenue_qoq_pct, revenue_yoy_pct, profit_yoy_pct
FROM rpt.quarterly_company_financials
ORDER BY year, quarter;

-- name: PB-04 | Current quarter region ranking vs same quarter last year
WITH cur AS (SELECT MAX(year * 10 + quarter) AS yq FROM rpt.quarterly_region_financials)
SELECT RANK() OVER (ORDER BY c.profit DESC) AS rank, c.region, c.quarter_label AS quarter,
       c.revenue, c.profit, c.margin_pct,
       p.profit AS profit_same_qtr_last_year,
       ROUND(100.0 * (c.profit / NULLIF(p.profit, 0) - 1), 1) AS profit_yoy_pct
FROM rpt.quarterly_region_financials c
CROSS JOIN cur
LEFT JOIN rpt.quarterly_region_financials p
  ON p.region = c.region AND p.year = c.year - 1 AND p.quarter = c.quarter
WHERE c.year * 10 + c.quarter = cur.yq
ORDER BY rank;

-- name: PB-05 | Annual revenue and profit by region
SELECT year, region, SUM(units_completed) AS units, SUM(revenue) AS revenue,
       SUM(cost) AS cost, SUM(profit) AS profit,
       ROUND(100.0 * SUM(profit) / NULLIF(SUM(revenue), 0), 1) AS margin_pct
FROM rpt.quarterly_region_financials
GROUP BY year, region
ORDER BY year, profit DESC;

-- name: PB-06 | Outcome mix by region, current quarter
WITH cur AS (SELECT MAX(quarter_label) AS q FROM rpt.quarterly_outcome_mix)
SELECT m.region, m.outcome, m.units, m.revenue, m.profit, m.units_repaired,
       ROUND(100.0 * m.units / SUM(m.units) OVER (PARTITION BY m.region), 1) AS pct_of_region
FROM rpt.quarterly_outcome_mix m JOIN cur ON m.quarter_label = cur.q
ORDER BY m.region, m.units DESC;

-- name: PB-07 | Monthly return rate by product (last 6 months)
SELECT month_label AS month, sku, units_returned, units_sold, return_rate_pct
FROM rpt.monthly_return_rate
WHERE month_label >= (SELECT strftime(MAX(strptime(month_label, '%Y-%m')) - INTERVAL 5 MONTH, '%Y-%m')
                      FROM rpt.monthly_return_rate)
ORDER BY month, sku;

-- name: PB-08 | Vendor claim recovery by vendor (all quarters)
SELECT vendor_name AS vendor, SUM(claims) AS claims, SUM(claims_settled) AS settled,
       SUM(claims_open) AS open, SUM(cash_recovered) AS cash_recovered
FROM rpt.vendor_claim_recovery
GROUP BY vendor_name
ORDER BY cash_recovered DESC;

-- name: PB-09 | Open pipeline by region and status
SELECT region, item_status, units, units_over_7_days
FROM rpt.open_pipeline
ORDER BY region, units DESC;

-- name: PB-10 | Data freshness (which intraday load these numbers reflect)
SELECT warehouse_batch_id, sweep_type, ods_high_watermark_utc, warehouse_loaded_at,
       reporting_refreshed_at, fact_rows
FROM rpt.data_freshness;
