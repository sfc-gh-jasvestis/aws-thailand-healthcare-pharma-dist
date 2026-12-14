-- ============================================================================
-- 06_INTELLIGENCE.SQL - search, anomaly detection, semantic view, agent,
-- live late-order alert and on-demand refresh DAG.
-- Run with snowflake/run_intelligence.py (substitutes checked __DEMO_DB__ /
-- __DEMO_WH__ / __ALERT_EMAIL__). Requires 00-05, plus 08 (Snowflake only) or
-- aws/setup_aws.py (AWS build) for RAW.LIVE_ORDERS.
-- Alerts and tasks are created SUSPENDED; run them with EXECUTE ALERT / EXECUTE TASK.
-- ============================================================================
USE DATABASE __DEMO_DB__;
CREATE SCHEMA IF NOT EXISTS SEARCH;
CREATE SCHEMA IF NOT EXISTS APP;

-- ---------- Synthetic fulfilment disruption SOPs (clearly synthetic) ----------
CREATE OR REPLACE TABLE SEARCH.PLAYBOOK_DOCS AS
WITH causes AS (
  SELECT DISTINCT r.DISRUPTION_CAUSE, s.CATEGORY
  FROM RAW.BRANCH_DAILY r JOIN RAW.BRANCHES s ON s.ID = r.ENTITY_ID
  WHERE r.DISRUPTION_HOURS > 0
)
SELECT
  'PLB-' || LPAD(ROW_NUMBER() OVER (ORDER BY CATEGORY, DISRUPTION_CAUSE)::VARCHAR, 3, '0') AS DOC_ID,
  'SOP' AS DOC_TYPE,
  CATEGORY,
  DISRUPTION_CAUSE,
  CATEGORY || ' - ' || DISRUPTION_CAUSE || ' fulfilment disruption SOP' AS TITLE,
  'Synthetic demo SOP. Service line: ' || CATEGORY || '. Disruption cause: ' || DISRUPTION_CAUSE || '. '
  || 'Step 1: open a fulfilment incident for the branch and tell affected hospitals, pharmacies and clinics the revised delivery window until the incident is triaged. '
  || 'Step 2: ' || CASE
       WHEN DISRUPTION_CAUSE = 'Picker shortage' THEN 'move pickers from the nearest branch with spare capacity, batch small orders into multi-order pick waves, and move the latest same-day order cut-off one hour earlier.'
       WHEN DISRUPTION_CAUSE = 'Delivery van delay' THEN 'release the affected routes to the backup van pool, call the receiving pharmacy team at each site with the new arrival time, and log the delay for the weekly transport review.'
       WHEN DISRUPTION_CAUSE = 'Cycle count overdue' THEN 'run the overdue cycle count on the fastest-moving lines first, block lines with an unconfirmed lot or expiry record from allocation, and confirm the next count date with the branch manager.'
       WHEN DISRUPTION_CAUSE = 'Stock record mismatch' THEN 'recount the mismatched lines by lot, offer the customer an approved alternative pack size or a partial delivery before picking starts, and correct the stock record for the branch.'
       WHEN DISRUPTION_CAUSE = 'Dispatch dock backlog' THEN 'open a second dispatch lane, load by route order, and stage checked orders in numbered dock bays.'
       WHEN DISRUPTION_CAUSE = 'Route consolidation delay' THEN 'split the consolidated clinic route into two shorter runs, send urgent clinic orders on the next available van, and review the route plan before the next cut-off.'
       WHEN DISRUPTION_CAUSE = 'Cold room temperature hold' THEN 'keep affected stock in quarantine until quality assurance releases it, pick from the backup cold room, and record the hold reference on each delayed order.'
       WHEN DISRUPTION_CAUSE = 'Insulated packaging shortage' THEN 'draw qualified shippers from the nearest branch, prioritise orders with the shortest delivery window, and raise an urgent packaging order.'
       WHEN DISRUPTION_CAUSE = 'Supplier inbound delay' THEN 'confirm the revised supplier arrival date, allocate available stock to the earliest tender call-off dates first, and tell the customer which lines will follow.'
       WHEN DISRUPTION_CAUSE = 'Order system outage' THEN 'switch to the manual order log, pick only confirmed orders, and re-enter every manual order once the system is back.'
       WHEN DISRUPTION_CAUSE = 'Flood road closure' THEN 'move every branch in the city to the alternative route plan, hold non-urgent deliveries, and send customers a realistic delivery window.'
       ELSE 'review the disruption against the branch profile and escalate if unexplained.'
     END
  || ' Step 3: if late orders at the branch stay above 10% or the average order-to-ready time stays above 6 hours after one day, keep the incident open and request a branch capacity review. '
  || 'Step 4: record the resolution; if a cycle count was overdue, log it for the weekly stock record accuracy report.' AS CONTENT
FROM causes;

CREATE OR REPLACE CORTEX SEARCH SERVICE SEARCH.PLAYBOOK_SEARCH
  ON CONTENT
  ATTRIBUTES CATEGORY, DISRUPTION_CAUSE
  WAREHOUSE = __DEMO_WH__
  TARGET_LAG = '7 days'
AS (SELECT DOC_ID, TITLE, CATEGORY, DISRUPTION_CAUSE, CONTENT FROM SEARCH.PLAYBOOK_DOCS);

-- ---------- Order-to-ready time anomaly detection (train first 75 days, detect last 15) ----------
CREATE OR REPLACE VIEW ML.FULFIL_HOURS_SERIES AS
SELECT ENTITY_ID, EVENT_DATE::TIMESTAMP_NTZ AS TS, AVG_FULFIL_HOURS::FLOAT AS FULFIL_HOURS
FROM RAW.BRANCH_DAILY;
CREATE OR REPLACE VIEW ML.FULFIL_HOURS_TRAIN AS
SELECT * FROM ML.FULFIL_HOURS_SERIES WHERE TS < (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.FULFIL_HOURS_SERIES);
CREATE OR REPLACE VIEW ML.FULFIL_HOURS_DETECT AS
SELECT * FROM ML.FULFIL_HOURS_SERIES WHERE TS >= (SELECT DATEADD(day, -15, MAX(TS)) FROM ML.FULFIL_HOURS_SERIES);

CREATE OR REPLACE SNOWFLAKE.ML.ANOMALY_DETECTION ML.FULFIL_HOURS_ANOMALY_MODEL(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.FULFIL_HOURS_TRAIN'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'FULFIL_HOURS',
  LABEL_COLNAME => '');

CREATE OR REPLACE TABLE ML.FULFIL_HOURS_ANOMALIES AS
SELECT SERIES::VARCHAR AS ENTITY_ID, TS::DATE AS EVENT_DATE, Y AS FULFIL_HOURS, FORECAST AS EXPECTED,
       LOWER_BOUND, UPPER_BOUND, IS_ANOMALY, PERCENTILE
FROM TABLE(ML.FULFIL_HOURS_ANOMALY_MODEL!DETECT_ANOMALIES(
  INPUT_DATA => SYSTEM$REFERENCE('VIEW', 'ML.FULFIL_HOURS_DETECT'),
  SERIES_COLNAME => 'ENTITY_ID', TIMESTAMP_COLNAME => 'TS', TARGET_COLNAME => 'FULFIL_HOURS'));

-- ---------- Semantic view ----------
CREATE OR REPLACE SEMANTIC VIEW APP.PHARMA_DIST_ANALYTICS
  TABLES (
    branches AS CURATED.PERFORMANCE_SUMMARY PRIMARY KEY (ENTITY_ID)
      COMMENT = 'One row per distribution branch (one service line in one Thai city), 90-day totals',
    risk AS ML.DISRUPTION_RISK_SCORES PRIMARY KEY (ENTITY_ID)
      COMMENT = 'Latest next-7-day fulfilment-disruption probability per branch',
    causes AS CURATED.CAUSE_SUMMARY PRIMARY KEY (DISRUPTION_CAUSE)
      COMMENT = 'Disruption branch-days, disruption hours and late orders by disruption cause, 90 days',
    daily AS CURATED.TREND_ANALYSIS PRIMARY KEY (METRIC_DATE)
      COMMENT = 'Network-wide totals per day'
  )
  RELATIONSHIPS (risk_branch AS risk (ENTITY_ID) REFERENCES branches)
  FACTS (
    branches.orders_f AS ORDER_COUNT,
    branches.fulfilled_f AS FULFILLED_COUNT,
    branches.late_f AS LATE_COUNT,
    branches.cancelled_f AS CANCELLED_COUNT,
    branches.sales_f AS NET_SALES_USD,
    branches.disruption_hours_f AS DISRUPTION_HOURS,
    branches.disruption_days_f AS DISRUPTION_DAYS,
    branches.sync_due_f AS SYNC_DUE,
    branches.sync_done_f AS SYNC_DONE,
    branches.passes_f AS AVG_PICK_PASSES,
    branches.hours_f AS AVG_FULFIL_HOURS,
    risk.disruption_prob_f AS DISRUPTION_PROB_7D,
    causes.cause_days_f AS DISRUPTION_DAYS,
    causes.cause_hours_f AS DISRUPTION_HOURS,
    causes.cause_late_f AS LATE_COUNT,
    causes.cause_orders_f AS ORDER_COUNT,
    daily.day_orders_f AS ORDER_COUNT,
    daily.day_fulfilled_f AS FULFILLED_COUNT,
    daily.day_late_f AS LATE_COUNT,
    daily.day_sales_f AS NET_SALES_USD
  )
  DIMENSIONS (
    branches.branch_id AS ENTITY_ID WITH SYNONYMS = ('branch', 'distribution branch', 'distribution centre'),
    branches.branch_name AS ENTITY_NAME,
    branches.city AS REGION WITH SYNONYMS = ('city', 'region', 'market')
      COMMENT = 'Thai city: Bangkok, Chiang Mai, Khon Kaen, Phitsanulok or Hat Yai',
    branches.service_line AS CATEGORY WITH SYNONYMS = ('service line', 'customer segment', 'line of business')
      COMMENT = 'Hospital supply, Retail pharmacy, Clinic supply, Cold chain or Tender call-off',
    branches.branch_tier AS BRANCH_TIER COMMENT = 'Branch operating complexity tier 1 (simple) to 3 (complex)',
    risk.risk_band AS RISK_BAND COMMENT = 'High >= 0.5, Medium >= 0.25, else Low',
    risk.scored_as_of AS SCORED_AS_OF,
    causes.disruption_cause AS DISRUPTION_CAUSE WITH SYNONYMS = ('cause', 'disruption reason', 'reason'),
    daily.metric_date AS METRIC_DATE
  )
  METRICS (
    branches.branch_count AS COUNT(branches.branch_id) WITH SYNONYMS = ('number of branches', 'branches monitored', 'entities', 'distribution centres'),
    branches.on_time_fulfilment_pct AS 100 * SUM(branches.fulfilled_f) / NULLIF(SUM(branches.orders_f), 0)
      WITH SYNONYMS = ('on-time fulfilment rate', 'on-time rate', 'promise kept rate')
      COMMENT = 'Orders fulfilled within the promised time / orders placed',
    branches.cancellation_rate_pct AS 100 * SUM(branches.cancelled_f) / NULLIF(SUM(branches.orders_f), 0)
      WITH SYNONYMS = ('order cancellation rate', 'cancel rate')
      COMMENT = 'Orders cancelled before fulfilment / orders placed',
    branches.total_orders AS SUM(branches.orders_f) WITH SYNONYMS = ('orders', 'order volume', 'orders placed'),
    branches.total_fulfilled AS SUM(branches.fulfilled_f) WITH SYNONYMS = ('orders fulfilled on time', 'on-time orders'),
    branches.total_late AS SUM(branches.late_f) WITH SYNONYMS = ('late orders', 'missed promises', 'late fulfilment'),
    branches.total_disruption_hours AS SUM(branches.disruption_hours_f) WITH SYNONYMS = ('disruption hours', 'fulfilment disruption'),
    branches.total_disruption_days AS SUM(branches.disruption_days_f),
    branches.total_sales_usd AS SUM(branches.sales_f) WITH SYNONYMS = ('net sales', 'sales', 'sales in USD'),
    branches.cycle_count_on_time_pct AS 100 * SUM(branches.sync_done_f) / NULLIF(SUM(branches.sync_due_f), 0)
      COMMENT = 'Inventory cycle counts completed on schedule / cycle counts due',
    branches.mean_pick_passes AS AVG(branches.passes_f),
    branches.mean_fulfil_hours AS AVG(branches.hours_f),
    risk.avg_disruption_prob AS AVG(risk.disruption_prob_f),
    causes.cause_disruption_days AS SUM(causes.cause_days_f),
    causes.cause_disruption_hours AS SUM(causes.cause_hours_f),
    causes.cause_late AS SUM(causes.cause_late_f),
    causes.cause_late_pct AS 100 * SUM(causes.cause_late_f) / NULLIF(SUM(causes.cause_orders_f), 0),
    daily.daily_orders AS SUM(daily.day_orders_f),
    daily.daily_fulfilled AS SUM(daily.day_fulfilled_f),
    daily.daily_late AS SUM(daily.day_late_f),
    daily.daily_sales_usd AS SUM(daily.day_sales_f)
  )
  COMMENT = 'Synthetic Thai pharmaceutical distribution operations analytics (demo)';

-- ---------- Cortex Agent ----------
CREATE OR REPLACE AGENT APP.PHARMA_DIST_OPS_AGENT
  COMMENT = 'Distribution operations assistant over a synthetic Thai pharmaceutical distribution network'
  FROM SPECIFICATION
$$
models:
  orchestration: claude-sonnet-4-5
instructions:
  response: "Answer only from tool results. State that data is synthetic. Give branch IDs and numbers with units (USD, %, hours)."
  orchestration: "Use pharma_dist_analyst for orders, on-time fulfilment rate, late orders, cancellations, disruption hours, net sales, inventory cycle counts, distribution branches, cities, service lines, disruption causes and disruption risk. Use playbook_search for fulfilment disruption procedures."
tools:
  - tool_spec:
      type: cortex_analyst_text_to_sql
      name: pharma_dist_analyst
      description: "Orders placed, orders fulfilled on time, on-time fulfilment rate, late orders, order cancellations, fulfilment disruption hours, net sales in USD, cycle count on-time rate, disruption causes and fulfilment-disruption risk scores by branch, city and service line"
  - tool_spec:
      type: cortex_search
      name: playbook_search
      description: "Synthetic fulfilment disruption SOPs by service line and disruption cause"
tool_resources:
  pharma_dist_analyst:
    semantic_view: __DEMO_DB__.APP.PHARMA_DIST_ANALYTICS
    execution_environment:
      type: warehouse
      warehouse: __DEMO_WH__
  playbook_search:
    name: __DEMO_DB__.SEARCH.PLAYBOOK_SEARCH
    max_results: 3
    id_column: DOC_ID
    title_column: TITLE
$$;

-- ---------- Live late-order alert ----------
CREATE TABLE IF NOT EXISTS APP.ALERT_LOG (
  ALERTED_AT TIMESTAMP_LTZ DEFAULT CURRENT_TIMESTAMP(), BRANCH_ID VARCHAR,
  EVENT_TS TIMESTAMP_NTZ, ORDER_VALUE_USD FLOAT, READY_MINUTES FLOAT, PLAYBOOK_HINT VARCHAR);

CREATE OR REPLACE NOTIFICATION INTEGRATION TH_HEALTHCARE_PHARMA_DIST_EMAIL_INT
  TYPE = EMAIL ENABLED = TRUE ALLOWED_RECIPIENTS = ('__ALERT_EMAIL__');

CREATE OR REPLACE PROCEDURE APP.LOG_LIVE_ALERTS()
RETURNS NUMBER
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
DECLARE
  n NUMBER;
BEGIN
  INSERT INTO APP.ALERT_LOG (BRANCH_ID, EVENT_TS, ORDER_VALUE_USD, READY_MINUTES, PLAYBOOK_HINT)
    SELECT t.BRANCH_ID, t.EVENT_TS, t.ORDER_VALUE_USD, t.READY_MINUTES,
           'Check ' || z.CATEGORY || ' fulfilment disruption SOPs; current risk band ' || COALESCE(s.RISK_BAND, 'n/a')
    FROM RAW.LIVE_ORDERS t
    JOIN RAW.BRANCHES z ON z.ID = t.BRANCH_ID
    LEFT JOIN ML.DISRUPTION_RISK_SCORES s ON s.ENTITY_ID = t.BRANCH_ID
    WHERE t.STATUS = 'LATE'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.BRANCH_ID = t.BRANCH_ID AND l.EVENT_TS = t.EVENT_TS);
  n := SQLROWCOUNT;
  IF (n > 0) THEN
    CALL SYSTEM$SEND_EMAIL('TH_HEALTHCARE_PHARMA_DIST_EMAIL_INT', '__ALERT_EMAIL__',
      '[Demo] Late order alert',
      'New late orders logged in APP.ALERT_LOG: ' || :n || '. Data is synthetic.');
  END IF;
  RETURN n;
END;
$$;

CREATE OR REPLACE ALERT APP.LIVE_ORDER_ALERT
  WAREHOUSE = __DEMO_WH__
  SCHEDULE = '5 MINUTE'
  IF (EXISTS (
    SELECT 1 FROM RAW.LIVE_ORDERS t
    WHERE t.STATUS = 'LATE'
      AND NOT EXISTS (SELECT 1 FROM APP.ALERT_LOG l WHERE l.BRANCH_ID = t.BRANCH_ID AND l.EVENT_TS = t.EVENT_TS)))
  THEN CALL APP.LOG_LIVE_ALERTS();

-- ---------- On-demand refresh DAG (suspended; run with EXECUTE TASK APP.TASK_REFRESH_CURATED) ----------
CREATE OR REPLACE PROCEDURE APP.REFRESH_CURATED()
RETURNS VARCHAR
LANGUAGE SQL
EXECUTE AS OWNER
AS
$$
BEGIN
  ALTER DYNAMIC TABLE CURATED.PERFORMANCE_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.TREND_ANALYSIS REFRESH;
  ALTER DYNAMIC TABLE CURATED.CAUSE_SUMMARY REFRESH;
  ALTER DYNAMIC TABLE CURATED.KPI_SUMMARY REFRESH;
  RETURN 'refreshed';
END;
$$;

CREATE OR REPLACE TASK APP.TASK_REFRESH_CURATED
  WAREHOUSE = __DEMO_WH__
AS
  CALL APP.REFRESH_CURATED();

CREATE OR REPLACE TASK APP.TASK_RESCORE_RISK
  WAREHOUSE = __DEMO_WH__
  AFTER APP.TASK_REFRESH_CURATED
AS
  CREATE OR REPLACE TABLE ML.DISRUPTION_RISK_SCORES COPY GRANTS AS
  WITH latest AS (
    SELECT * FROM ML.DISRUPTION_FEATURES QUALIFY ROW_NUMBER() OVER (PARTITION BY ENTITY_ID ORDER BY EVENT_DATE DESC) = 1
  ), p AS (
    SELECT ENTITY_ID, EVENT_DATE,
           ML.DISRUPTION_RISK_MODEL!PREDICT(INPUT_DATA => OBJECT_CONSTRUCT(
             'CATEGORY', CATEGORY, 'BRANCH_TIER', BRANCH_TIER, 'BRANCH_AGE_YEARS', BRANCH_AGE_YEARS,
             'AVG_PICK_PASSES', AVG_PICK_PASSES, 'AVG_FULFIL_HOURS', AVG_FULFIL_HOURS,
             'FULFIL_HOURS_7D', FULFIL_HOURS_7D, 'DISRUPTION_HOURS_30D', DISRUPTION_HOURS_30D)) AS PRED
    FROM latest
  )
  SELECT ENTITY_ID, EVENT_DATE AS SCORED_AS_OF, ROUND(PRED:probability:DISRUPTION::FLOAT, 4) AS DISRUPTION_PROB_7D,
         CASE WHEN PRED:probability:DISRUPTION::FLOAT >= 0.5 THEN 'High'
              WHEN PRED:probability:DISRUPTION::FLOAT >= 0.25 THEN 'Medium' ELSE 'Low' END AS RISK_BAND,
         CURRENT_TIMESTAMP() AS SCORED_AT
  FROM p;
