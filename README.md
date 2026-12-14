# Thailand Pharmaceutical Distribution Operations - Late Orders and Disruption Risk

Order fulfilment operations for **40 distribution branches of a fictional Thai pharmaceutical distributor across 5 cities** (Bangkok, Chiang Mai, Khon Kaen, Phitsanulok, Hat Yai) and 5 service lines (hospital supply, retail pharmacy, clinic supply, cold chain, tender call-off) using Snowflake, optionally with AWS: from a live late order to a 7-day fulfilment-disruption risk score, an alert email and an AI action memo for the distribution operations team. The data is synthetic and aggregate (orders per branch per day); there are no patient-level records and no clinical claims.

## Architecture

A pharmaceutical distribution pipeline built on **Snowflake** (Dynamic Tables, Snowflake ML, Cortex Search, Cortex Agent, Cortex AI_COMPLETE, SPCS) and, in the full build, **AWS** (Amazon Data Firehose, S3, Bedrock Claude, QuickSight + Amazon Q). Order fulfilment events land in `RAW.LIVE_ORDERS`. Dynamic tables curate 90 days of branch-day history: orders placed by hospitals, pharmacies and clinics, orders delivered on time, late orders, cancellations, fulfilment disruption hours, net sales in USD and stock cycle count timeliness. Snowflake ML scores 7-day fulfilment-disruption risk per branch, forecasts network-wide late orders and flags order-to-ready time anomalies. A Cortex Agent answers questions with SOP citations, and an LLM drafts the distribution action memo.

Interactive diagrams (hover for object names): [Snowflake only](docs/architecture-snowflake.html) | [AWS + Snowflake](docs/architecture-aws.html). The app shows both on its Architecture & Data tab, the current build first. Regenerate them with `python3 docs/build_architecture.py aws` and `python3 docs/build_architecture.py snowflake`.

```mermaid
flowchart LR
    subgraph AWS
      SIM[publish_orders.py] --> FH[Amazon Data Firehose<br/>stream th-healthcare-pharma-dist-orders]
      FH -->|batched JSON| S3[(Amazon S3<br/>orders/ landing)]
      BR[Amazon Bedrock<br/>Claude Sonnet 4.5]
      QS[Amazon QuickSight<br/>dashboard + Q topic]
    end
    subgraph Snowflake
      S3 -->|SQS event| PIPE[Snowpipe AUTO_INGEST] --> LIVE[RAW.LIVE_ORDERS]
      GEN[02_raw_tables.sql<br/>seeded generator] --> RAW[RAW.BRANCHES / BRANCH_DAILY / STAFF_TRAINING]
      RAW --> DT[CURATED dynamic tables]
      RAW --> ML[Snowflake ML<br/>CLASSIFICATION risk, FORECAST,<br/>ANOMALY_DETECTION]
      DT --> SV[Semantic view<br/>APP.PHARMA_DIST_ANALYTICS]
      RAW --> CS[Cortex Search<br/>disruption SOPs]
      SV --> AG[Cortex Agent<br/>APP.PHARMA_DIST_OPS_AGENT]
      CS --> AG
      LIVE --> AL[Alert APP.LIVE_ORDER_ALERT<br/>+ email]
      UDF[APP.BEDROCK_GENERATE<br/>external access UDF]
      TK[Task graph: refresh, then rescore]
      APP[Next.js app on SPCS]
    end
    BR <--> UDF
    DT --> APP
    ML --> APP
    LIVE --> APP
    AG --> APP
    UDF --> APP
    DT --> QS
    ML --> QS
    LIVE --> QS
```

The Snowflake-only build drops the AWS subgraph: `APP.SIMULATE_ORDERS` writes to `RAW.LIVE_ORDERS`, and the app calls Cortex `AI_COMPLETE` instead of the Bedrock UDF.

## Snowflake Capabilities

| Capability | Implementation |
|-----------|---------------|
| Dynamic Tables | `CURATED.KPI_SUMMARY`, `PERFORMANCE_SUMMARY`, `CAUSE_SUMMARY`, `TREND_ANALYSIS` from the RAW tables |
| Snowflake ML | CLASSIFICATION 7-day fulfilment-disruption risk (`ML.DISRUPTION_RISK_SCORES`), 14-day late-order FORECAST, order-to-ready time ANOMALY_DETECTION |
| Cortex Search | 18 synthetic fulfilment disruption SOPs (one per service line and disruption cause) in `SEARCH.PLAYBOOK_SEARCH` |
| Semantic View | `APP.PHARMA_DIST_ANALYTICS` over branches, disruption causes, daily totals and risk |
| Cortex Agent | `APP.PHARMA_DIST_OPS_AGENT`: Cortex Analyst over the semantic view plus Cortex Search for SOP citations |
| Cortex AI | `AI_COMPLETE('claude-sonnet-4-5')` for grounded answers, and for the action memo in the Snowflake-only build |
| Alerts + Tasks | `APP.LIVE_ORDER_ALERT` logs LATE orders and sends email; task graph `TASK_REFRESH_CURATED`, then `TASK_RESCORE_RISK` |
| Snowpark Container Services | Next.js app `APP.TH_HEALTHCARE_PHARMA_DIST_APP` with 6 tabs: Executive Cockpit, Predictive, Controls, Live Orders, Ask AI, Architecture & Data |
| Snowpipe | `RAW.LIVE_ORDERS_PIPE` AUTO_INGEST from S3 (AWS build only) |

## AWS Services

Used only in the AWS + Snowflake build.

| Service | Role in Demo |
|---------|-------------|
| Amazon Data Firehose | Direct PUT stream `th-healthcare-pharma-dist-orders` receives simulated order fulfilment events and writes batches to S3 |
| Amazon S3 | Landing bucket (`orders/`). An event notification goes to the Snowpipe SQS queue |
| Amazon Bedrock | Claude Sonnet 4.5 writes the action memo, called from Snowflake through an external-access UDF |
| Amazon QuickSight | DIRECT_QUERY executive dashboard over Snowflake (daily late orders, disruption hours by branch, fulfilment-disruption risk) |
| Amazon Q | Natural-language questions over the QuickSight topic `th-healthcare-pharma-dist-topic` |
| AWS IAM | Least-privilege roles for S3, Firehose and Bedrock |

## Personas

These personas are fictional.

| Persona | Role | Key Questions |
|---------|------|---------------|
| **Siriporn Wattanakul** | VP Distribution Operations | "What is our on-time fulfilment rate across cities and service lines?" "Which disruption causes cost us the most late orders to hospitals and pharmacies?" |
| **Thanawat Srisuk** | Branch Network & Transport Planning Lead | "Which branches are at risk of a fulfilment disruption this week, and which SOP applies?" |

## Data

All data is synthetic and seeded, so every rebuild reproduces it. The distributor, its branches, customers and people are fictional; the cities are real Thai cities used as regions. Records are aggregate branch-day counts, with no patient-level data.

| Table | Rows | Description |
|-------|------|-------------|
| RAW.BRANCHES | 40 | Distribution branches: one of 5 service lines (Hospital supply, Retail pharmacy, Clinic supply, Cold chain, Tender call-off) in one of 5 cities, with branch tier, branch age and stock cycle count interval |
| RAW.BRANCH_DAILY | 3,600 | Daily branch observations over 90 days (aggregate counts only): orders placed, orders fulfilled on time, late orders, cancellations, net sales (USD), disruption hours and cause, cycle counts due and completed on time, average pick passes per order and average order-to-ready hours |
| RAW.STAFF_TRAINING | 40 | Required, on-file and pending warehouse staff training checks per branch (lot and expiry picking, pharmacy handover, clinic route, cold chain packing, tender order handling) |
| SEARCH.PLAYBOOK_DOCS | 18 | Synthetic fulfilment disruption SOPs indexed for Cortex Search |
| RAW.LIVE_ORDERS | Grows during the demo | Live order fulfilment events from Firehose (AWS build) or `APP.SIMULATE_ORDERS` (Snowflake-only build) |
| ML.DISRUPTION_RISK_SCORES | 40 | 7-day fulfilment-disruption probability and risk band per branch |

## Build Instructions

### Prerequisites
- Snowflake account with ACCOUNTADMIN access, and Cortex AI enabled (AI_COMPLETE, Search, Agent).
- An X-Small warehouse with auto-suspend at or below 120 s, and an existing SPCS compute pool.
- Python 3.11+, `snowflake-connector-python`, Node.js 22+, Docker and the `snow` CLI.
- App image: run `snow spcs image-registry login`, then build and push `th-healthcare-pharma-dist-app:v1` to the database's `APP.IMAGES` repository (see the header of `snowflake/07_deploy_app.sql`).
- AWS build only: `boto3`, AWS credentials for the target account (us-west-2) with Bedrock access, and QuickSight Enterprise.

### SPCS App
```
<DATABASE>.APP.TH_HEALTHCARE_PHARMA_DIST_APP
```

### Tests
```bash
python -m pytest aws snowflake quicksight
python scripts/validate_contract.py
```

Both run offline with no credentials (`pip install pytest botocore snowflake-connector-python`); CI runs them on every push and pull request.

For a local run, put `SNOWFLAKE_ACCOUNT`, `SNOWFLAKE_USER`, `SNOWFLAKE_DATABASE`, `SNOWFLAKE_WAREHOUSE`, `SNOWFLAKE_AUTHENTICATOR=PROGRAMMATIC_ACCESS_TOKEN`, `SNOWFLAKE_TOKEN` and `DEMO_PLATFORM` in the environment, then run `npm --prefix app run build && npm --prefix app start`.

## Build Modes

Both modes share the same core. They differ in three places, and the app's `DEMO_PLATFORM` setting (in its SPCS spec) switches the memo provider and the Live Orders tab.

| Layer | Snowflake Only | Full AWS + Snowflake |
|---|---|---|
| Live orders | `CALL APP.SIMULATE_ORDERS(n)` inserts simulated order fulfilment events into `RAW.LIVE_ORDERS`. This simulates an order feed; it is not Snowpipe Streaming | `aws/publish_orders.py` to Amazon Data Firehose, then S3, SQS and Snowpipe AUTO_INGEST |
| Action memo | Cortex `AI_COMPLETE('claude-sonnet-4-5')` | Amazon Bedrock Claude Sonnet 4.5 through `APP.BEDROCK_GENERATE` |
| BI and natural-language questions | The SPCS app is the dashboard; questions go to the Cortex Agent | Also a QuickSight dashboard and an Amazon Q topic |
| App setting | `DEMO_PLATFORM: snowflake` | `DEMO_PLATFORM: aws` |

### Snowflake Only

```bash
# 1. Core data and dynamic tables (guarded: new isolated database only)
python snowflake/run_core.py --database THAILAND_HEALTHCARE_PHARMA_DIST_SNOWFLAKE --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --apply
# 2. Native order feed, ML, search, semantic view, agent, alert and task graph
python snowflake/run_intelligence.py --database THAILAND_HEALTHCARE_PHARMA_DIST_SNOWFLAKE --platform snowflake --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com
# 3. App on SPCS with DEMO_PLATFORM=snowflake (push the image first)
python snowflake/run_intelligence.py --database THAILAND_HEALTHCARE_PHARMA_DIST_SNOWFLAKE --platform snowflake --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com --files 07_deploy_app.sql --compute-pool <COMPUTE_POOL>
```

During the demo:
- Run `CALL APP.SIMULATE_ORDERS(20)` to add live orders. For a continuous feed, run `ALTER TASK APP.TASK_SIMULATE_ORDERS RESUME`, and `SUSPEND` it afterwards.
- Run `EXECUTE ALERT APP.LIVE_ORDER_ALERT` to raise the alert email.
- Run `EXECUTE TASK APP.TASK_REFRESH_CURATED` to refresh the curated tables and rescore risk.

Afterwards, drop the database or run `ALTER SERVICE APP.TH_HEALTHCARE_PHARMA_DIST_APP SUSPEND`.

### Full AWS + Snowflake

```bash
# 1. Core data and dynamic tables (guarded: new isolated database only)
python snowflake/run_core.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --apply
# 2. AWS ingestion and Bedrock (dry run first, then --apply)
python aws/setup_aws.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --account <AWS_ACCOUNT_ID> --connection <CONNECTION> --apply
# 3. ML, search, semantic view, agent, alert and task graph
python snowflake/run_intelligence.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --platform aws --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com
# 4. App on SPCS with DEMO_PLATFORM=aws (push the image first)
python snowflake/run_intelligence.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --platform aws --warehouse <XS_WAREHOUSE> --connection <CONNECTION> --alert-email you@example.com --files 07_deploy_app.sql --compute-pool <COMPUTE_POOL>
# 5. QuickSight dashboard and Q topic (needs an existing Snowflake data source)
python quicksight/build_dashboards.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --account <AWS_ACCOUNT_ID> --principal-arn <QUICKSIGHT_USER_ARN> --data-source-arn <DATA_SOURCE_ARN> --prefix th-healthcare-pharma-dist --apply --update --with-topic
```

QuickSight objects must be shared with the QuickSight user who signs in (`--principal-arn`); otherwise the console shows nothing.

During the demo:
- Run `python aws/publish_orders.py --count 20` to send live order fulfilment events. Firehose buffers for up to 60 seconds before writing to S3.
- Run `EXECUTE ALERT APP.LIVE_ORDER_ALERT` to raise the alert email.
- Run `EXECUTE TASK APP.TASK_REFRESH_CURATED` to refresh the curated tables and rescore risk.

Afterwards, `python aws/teardown_aws.py --database THAILAND_HEALTHCARE_PHARMA_DIST_AWS --account <AWS_ACCOUNT_ID> --connection <CONNECTION> --apply` removes the AWS resources and the account-level Bedrock external-access and S3 storage integrations. It leaves the email integration `TH_HEALTHCARE_PHARMA_DIST_EMAIL_INT`, which the Snowflake-only build also uses.

## Business Impact

Industry guidance and Snowflake customer outcomes:
- **Vaccine supply chains must deliver under the right conditions**: "Strengthen supply chains to ensure that high-quality vaccines are always available in the right quantity and form at the right time, in the right place and stored and distributed under the right conditions" -- [WHO, Essential Programme on Immunization: Supply chain and logistics (quoting Immunization Agenda 2030)](https://www.who.int/teams/immunization-vaccines-and-biologicals/essential-programme-on-immunization/supply-chain)
- **IQVIA** (Snowflake customer, healthcare data and analytics): "With Snowflake, IQVIA can now load data in a matter of hours rather than days" -- [Snowflake customer story: IQVIA Provides Vital Healthcare Insights to the World with the Snowflake Data Cloud](https://www.snowflake.com/en/customers/all-customers/case-study/iqvia/)

## Key Demo Numbers

These figures are synthetic and come from the seeded demo data. Forecast and anomaly figures can shift slightly with the build day.

- **40 distribution branches** across 5 cities and 5 service lines, 3,600 branch-days over 90 days; **1,580,130 orders placed**, **1,485,102 delivered on time** and net sales of USD 102 M
- **On-time fulfilment rate 94.0%**: **66,039 late orders** missed their promised delivery time, and the order cancellation rate is 1.8% (28,989 orders)
- **348 fulfilment disruption hours** on **125 disruption branch-days**; the two city-wide flood road closures (Hat Yai and Phitsanulok) add the most (80 hours on 16 branch-days), followed by overdue cycle counts (58 hours on 21 branch-days)
- **Fulfilment-disruption model** out-of-time holdout (600 branch-days): precision 0.32, recall 0.12 at a 0.5 threshold, against a 0.24 base rate. Six branches are high risk; the top branch is DC-0002, at 89.0%
- **14-day late-order forecast** with prediction intervals; **40 of 640** branch-days flagged as order-to-ready time anomalies
- **Cycle count on-time rate 79.6%**, staff training coverage 45.8%, with 18 trainings pending
- **18 SOPs** indexed for Cortex Search and cited by ID in agent answers

## License

Apache 2.0 — See [LICENSE](LICENSE) for details.

This is a personal demo project and is not an official Snowflake offering. It comes with no support or warranty. Industry metrics cited are from publicly available third-party research and Snowflake customer stories; they represent reported outcomes and are not guarantees of results.
