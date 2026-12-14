# Thailand Pharmaceutical Distribution Operations

**Thailand - Healthcare: Pharmaceutical Distribution**
Use case: Late orders to hospitals, pharmacies and clinics, fulfilment disruptions and branch capacity risk

> Operations monitoring for 40 distribution branches of a fictional Thai pharmaceutical distributor across Bangkok, Chiang Mai, Khon Kaen, Phitsanulok and Hat Yai: dynamic tables, a holdout-evaluated fulfilment-disruption classifier, a late-order forecast and grounded AI answers. Data is synthetic and aggregate (branch-day counts); there are no patient-level records.

## Why Snowflake

- **Dynamic tables** reconcile orders placed, orders delivered on time, late orders, cancellations, disruption hours and cycle count timeliness from RAW branch data, with checks in `run_core.py`
- **Fulfilment-disruption classification** gives a holdout-evaluated next-7-day probability per branch
- **Late-order forecast** projects 14 days of network-wide late orders with prediction intervals, for branch capacity and transport planning
- **Grounded AI**: the Cortex Agent (Analyst over a semantic view, plus Search over SOPs) shows its SQL and SOP citations
- **Live orders**: a native simulator (Snowflake only) or Firehose, S3 and Snowpipe (AWS build), then an alert and email

## What is built

| | |
|---|---|
| Dimension table | `RAW.BRANCHES` (40 rows) |
| Fact table | `RAW.BRANCH_DAILY` (3,600 branch-days, 90 days) |
| Curated layer | `CURATED.KPI_SUMMARY`, `PERFORMANCE_SUMMARY`, `CAUSE_SUMMARY`, `TREND_ANALYSIS` |
| ML | `ML.DISRUPTION_RISK_SCORES`, `ML.DISRUPTION_RISK_HOLDOUT_METRICS`, `ML.LATE_FORECAST`, `ML.FULFIL_HOURS_ANOMALIES` |

Cities: Bangkok, Chiang Mai, Khon Kaen, Phitsanulok, Hat Yai.
Service lines: Hospital supply, Retail pharmacy, Clinic supply, Cold chain, Tender call-off.
The distributor and its customers are fictional; values are in USD.

## KPI cards (live from `CURATED.KPI_SUMMARY`; no fallback values)

| Card | Value from the seeded data |
|---|---|
| On-Time Fulfilment Rate | 94.0% |
| Late Orders | 66,039 |
| Fulfilment Disruption Hours | 348 |
| Order Cancellation Rate | 1.8% |
| Disruption Branch-Days | 125 |
| Net Sales (USD M) | 102 |
| Orders Fulfilled On Time | 1,485,102 |
| Cycle Count On-Time Rate | 79.6% |
| Distribution Branches Monitored | 40 |
| Staff Training Coverage | 45.8% |
| Staff Trainings Pending | 18 |

Values are synthetic. A rebuild reproduces them because the data is HASH-seeded; dates are relative to the build day, and forecast and anomaly figures can shift slightly with the build day.

## Demo flow

1. Executive Cockpit: KPIs, daily late orders, fulfilment disruption by cause, branch table
2. Predictive: holdout metrics, risk bands, 14-day late-order forecast, order-to-ready time anomalies
3. Controls: cycle count on-time rate, staff training coverage and pending trainings, cycle count on-time rate against disruption hours, then generate the action memo
4. Live Orders: run `CALL APP.SIMULATE_ORDERS(20)` (Snowflake only) or `python aws/publish_orders.py --count 20` (AWS build). Then run `EXECUTE ALERT APP.LIVE_ORDER_ALERT` and show the alert log and email.
5. Ask AI: the Cortex Agent answers metric questions through the semantic view and cites SOPs from Cortex Search. The SQL is shown.
6. QuickSight (AWS build): the same Snowflake tables through DIRECT_QUERY
7. Architecture: both builds side by side

## Talking points

- 94.0% of orders reach hospitals, pharmacies and clinics within the promised delivery time; the 66,039 late orders are where distribution operations time goes.
- The two flood road closures (Hat Yai and Phitsanulok) add the most disruption hours (80 of 348), followed by overdue cycle counts (58 hours). Each closure hits every branch in the city at once.
- The risk model is evaluated on a time-based holdout: precision 0.32 and recall 0.12 at 0.5, against a 0.24 base rate. Present it as triage, not a verdict.
- Flood closure days are excluded from model training, because they are not branch-driven.
- The data is operational and aggregate; it makes no clinical or product-quality claims.

## Business impact

Use only the sourced references in `README.md` (Business Impact).
