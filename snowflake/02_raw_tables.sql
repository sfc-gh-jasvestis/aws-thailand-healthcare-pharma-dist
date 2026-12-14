-- Synthetic branch-day observations for a fictional Thai pharmaceutical
-- distributor. A distribution branch serves one service line (hospital supply,
-- retail pharmacy, clinic supply, cold chain, tender call-off) in one Thai city.
-- Aggregate operational data only: no patient-level records.
-- Nothing is seeded as a prediction. Randomness is HASH-seeded, so every rebuild
-- is reproducible: per-branch disruption propensity, stock record drift
-- between cycle counts, overdue counts, service-line-weighted disruption causes,
-- and two city-wide flood road closures.
USE DATABASE IDENTIFIER($DEMO_DB);
USE SCHEMA RAW;
USE WAREHOUSE IDENTIFIER($DEMO_WH);

CREATE TABLE RAW.BRANCHES AS
WITH branches AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS BRANCH_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 40))
), draws AS (
  SELECT BRANCH_INDEX,
         MOD(ABS(HASH(BRANCH_INDEX, 'thpharmadist-age')), 1000000) / 1e6 AS U_AGE,
         MOD(ABS(HASH(BRANCH_INDEX, 'thpharmadist-rate')), 1000000) / 1e6 AS U_RATE,
         MOD(ABS(HASH(BRANCH_INDEX, 'thpharmadist-count')), 1000000) / 1e6 AS U_SYNC,
         MOD(ABS(HASH(BRANCH_INDEX, 'thpharmadist-discipline')), 1000000) / 1e6 AS U_DISCIPLINE,
         MOD(ABS(HASH(BRANCH_INDEX, 'thpharmadist-tier')), 1000000) / 1e6 AS U_TIER
  FROM branches
), labelled AS (
  SELECT *,
         -- Deterministic spread (5 and 8 are coprime): every city and service line is present.
         CASE MOD(BRANCH_INDEX, 5) WHEN 0 THEN 'Bangkok' WHEN 1 THEN 'Chiang Mai'
              WHEN 2 THEN 'Khon Kaen' WHEN 3 THEN 'Phitsanulok' ELSE 'Hat Yai' END AS CITY,
         CASE MOD(BRANCH_INDEX, 8) WHEN 0 THEN 'Hospital supply' WHEN 1 THEN 'Hospital supply'
              WHEN 2 THEN 'Hospital supply' WHEN 3 THEN 'Retail pharmacy' WHEN 4 THEN 'Retail pharmacy'
              WHEN 5 THEN 'Clinic supply' WHEN 6 THEN 'Cold chain' ELSE 'Tender call-off' END AS CHANNEL
  FROM draws
)
SELECT 'DC-' || LPAD(BRANCH_INDEX::VARCHAR, 4, '0') AS ID,
       CITY || ' ' || CHANNEL || ' branch ' || LPAD(BRANCH_INDEX::VARCHAR, 4, '0') AS NAME,
       CITY AS REGION, CHANNEL AS CATEGORY, BRANCH_INDEX,
       1 + FLOOR(U_TIER * 3) AS BRANCH_TIER,
       ROUND(0.5 + U_AGE * 11.5, 1) AS BRANCH_AGE_YEARS,
       -- Base daily probability of a fulfilment disruption 0.5%-2.9%; ~14% of
       -- branches are chronically hard to run (x3).
       (0.005 + U_RATE * 0.024) * IFF(U_RATE > 0.86, 3, 1) AS BASE_DISRUPTION_RATE,
       7 * (1 + FLOOR(U_SYNC * 3)) AS SYNC_INTERVAL_DAYS,
       0.62 + U_DISCIPLINE * 0.36 AS SYNC_ON_TIME_PROB,
       'Active' AS STATUS
FROM labelled;

CREATE TABLE RAW.BRANCH_DAILY AS
WITH days AS (
  SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1 AS DAY_INDEX
  FROM TABLE(GENERATOR(ROWCOUNT => 90))
), city_events AS (
  -- Two city-wide flood road closures; every branch in the city loses 5 fulfilment hours.
  SELECT * FROM VALUES (31, 'Hat Yai'), (58, 'Phitsanulok') AS o(DAY_INDEX, REGION)
), base AS (
  SELECT s.ID AS ENTITY_ID, s.BRANCH_INDEX, s.CATEGORY, s.REGION, s.BRANCH_AGE_YEARS,
         s.BASE_DISRUPTION_RATE, s.SYNC_INTERVAL_DAYS, s.SYNC_ON_TIME_PROB,
         d.DAY_INDEX,
         DATEADD('day', d.DAY_INDEX - 89, CURRENT_DATE()) AS EVENT_DATE,
         MOD(d.DAY_INDEX + s.BRANCH_INDEX * 3, s.SYNC_INTERVAL_DAYS) AS DAYS_SINCE_SYNC,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-short')), 1000000) / 1e6 AS U_SHORT,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-detect')), 1000000) / 1e6 AS U_DETECT,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-hours')), 1000000) / 1e6 AS U_HOURS,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-cause')), 1000000) / 1e6 AS U_CAUSE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-done')), 1000000) / 1e6 AS U_DONE,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-volume')), 1000000) / 1e6 AS U_VOLUME,
         MOD(ABS(HASH(s.ID, d.DAY_INDEX, 'thpharmadist-noise')), 1000000) / 1e6 AS U_NOISE,
         e.REGION IS NOT NULL AS CITY_EVENT
  FROM RAW.BRANCHES s CROSS JOIN days d
  LEFT JOIN city_events e ON e.DAY_INDEX = d.DAY_INDEX AND e.REGION = s.REGION
), counts AS (
  SELECT *,
         IFF(DAYS_SINCE_SYNC = 0, 1, 0) AS SYNC_DUE,
         IFF(DAYS_SINCE_SYNC = 0 AND U_DONE < SYNC_ON_TIME_PROB, 1, 0) AS SYNC_DONE,
         -- Stock record accuracy drifts between cycle counts; overdue counts
         -- carry the drift over.
         DAYS_SINCE_SYNC / SYNC_INTERVAL_DAYS + (1 - SYNC_ON_TIME_PROB) AS DRIFT
  FROM base
), risk AS (
  SELECT *,
         CASE WHEN U_SHORT < LEAST(0.5, BASE_DISRUPTION_RATE * (0.4 + 1.6 * DRIFT) * (1 + 1 / (1 + BRANCH_AGE_YEARS))) / 4 THEN 2
              WHEN U_SHORT < LEAST(0.5, BASE_DISRUPTION_RATE * (0.4 + 1.6 * DRIFT) * (1 + 1 / (1 + BRANCH_AGE_YEARS))) THEN 1
              ELSE 0 END AS DISRUPTION_RISK
  FROM counts
), disruptions AS (
  SELECT *,
         -- About 80% of at-risk days turn into measured disruption hours; staff
         -- borrowed from a nearby branch absorb the rest.
         IFF(CITY_EVENT, 5, IFF(U_DETECT < 0.8, DISRUPTION_RISK * (1 + FLOOR(U_HOURS * 3)), 0)) AS DISRUPTION_HOURS
  FROM risk
), measured AS (
  SELECT *,
         ROUND(CASE CATEGORY WHEN 'Hospital supply' THEN 520 WHEN 'Retail pharmacy' THEN 610
                             WHEN 'Clinic supply' THEN 240 WHEN 'Cold chain' THEN 150 ELSE 330 END
               * (0.7 + 0.6 * U_VOLUME) * (1 + 0.1 * DISRUPTION_RISK)) AS ORDER_COUNT,
         CASE CATEGORY WHEN 'Hospital supply' THEN 74 WHEN 'Retail pharmacy' THEN 41
                       WHEN 'Clinic supply' THEN 52 WHEN 'Cold chain' THEN 138 ELSE 96 END
           * (0.85 + 0.3 * U_NOISE) * (1 + 0.02 * DISRUPTION_HOURS) AS AVG_ORDER_USD
  FROM disruptions
), outcomes AS (
  SELECT *,
         ROUND(ORDER_COUNT * (0.028 + 0.016 * DRIFT + 0.03 * DISRUPTION_HOURS)) AS LATE_COUNT,
         ROUND(ORDER_COUNT * (0.012 + 0.012 * U_NOISE + 0.004 * DISRUPTION_HOURS)) AS CANCELLED_COUNT
  FROM measured
)
SELECT ENTITY_ID || '-' || TO_CHAR(EVENT_DATE, 'YYYYMMDD') AS EVENT_ID,
       ENTITY_ID, EVENT_DATE,
       ORDER_COUNT,
       ORDER_COUNT - LATE_COUNT - CANCELLED_COUNT AS FULFILLED_COUNT,
       LATE_COUNT, CANCELLED_COUNT,
       ROUND((ORDER_COUNT - CANCELLED_COUNT) * AVG_ORDER_USD) AS NET_SALES_USD,
       DISRUPTION_HOURS,
       CASE WHEN DISRUPTION_HOURS = 0 THEN 'None'
            WHEN CITY_EVENT THEN 'Flood road closure'
            WHEN CATEGORY = 'Hospital supply' THEN IFF(U_CAUSE < 0.45, 'Picker shortage', IFF(U_CAUSE < 0.8, 'Delivery van delay', 'Cycle count overdue'))
            WHEN CATEGORY = 'Retail pharmacy' THEN IFF(U_CAUSE < 0.4, 'Stock record mismatch', IFF(U_CAUSE < 0.75, 'Dispatch dock backlog', 'Cycle count overdue'))
            WHEN CATEGORY = 'Clinic supply' THEN IFF(U_CAUSE < 0.55, 'Route consolidation delay', 'Picker shortage')
            WHEN CATEGORY = 'Cold chain' THEN IFF(U_CAUSE < 0.5, 'Cold room temperature hold', 'Insulated packaging shortage')
            ELSE IFF(U_CAUSE < 0.5, 'Supplier inbound delay', IFF(U_CAUSE < 0.8, 'Stock record mismatch', 'Order system outage')) END AS DISRUPTION_CAUSE,
       SYNC_DUE, SYNC_DONE,
       ROUND(1.05 + 0.08 * DRIFT + 0.12 * DISRUPTION_RISK + 0.05 * U_NOISE, 2) AS AVG_PICK_PASSES,
       ROUND(3.0 + 1.5 * DRIFT + 2 * DISRUPTION_RISK + U_NOISE, 1) AS AVG_FULFIL_HOURS,
       CURRENT_TIMESTAMP() AS LOADED_AT
FROM outcomes;

-- Warehouse staff training checks per branch (snapshot).
CREATE TABLE RAW.STAFF_TRAINING AS
SELECT ID AS ENTITY_ID,
       CASE CATEGORY WHEN 'Hospital supply' THEN 'Lot and expiry picking training'
                     WHEN 'Retail pharmacy' THEN 'Pharmacy handover training'
                     WHEN 'Clinic supply' THEN 'Clinic route training'
                     WHEN 'Cold chain' THEN 'Cold chain packing training'
                     ELSE 'Tender order handling training' END AS DOC_TYPE,
       1 + MOD(ABS(HASH(ID, 'thpharmadist-req')), 5) AS REQUIRED_QTY,
       MOD(ABS(HASH(ID, 'thpharmadist-file')), 5) AS ON_FILE_QTY,
       IFF(MOD(ABS(HASH(ID, 'thpharmadist-file')), 5) < 1 + MOD(ABS(HASH(ID, 'thpharmadist-req')), 5),
           MOD(ABS(HASH(ID, 'thpharmadist-pending')), 3), 0) AS PENDING_QTY,
       CURRENT_DATE() AS SNAPSHOT_DATE
FROM RAW.BRANCHES;
