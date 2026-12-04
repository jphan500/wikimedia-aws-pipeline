# Wikimedia Recent Changes Pipeline on AWS
 
[![terraform](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/terraform.yml/badge.svg)](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/terraform.yml)
[![python](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/python.yml/badge.svg)](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/python.yml)
[![dbt](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/dbt.yml/badge.svg)](https://github.com/jphan500/wikimedia-aws-pipeline/actions/workflows/dbt.yml)
 
A near-real-time data pipeline on AWS. It ingests Wikimedia's live edit stream, lands it in S3, validates and filters English Wikipedia events into Parquet, and models them with dbt on Athena. Everything is defined in Terraform and designed to run on the AWS free tier.
 
**dbt docs and lineage:** https://jphan500.github.io/wikimedia-aws-pipeline/
 
## What this project demonstrates
 
- **Infrastructure as code:** Terraform with remote state, deployed from GitHub Actions through OIDC (no AWS keys stored in GitHub).
- **Safe, repeatable ingestion:** checkpointing, deterministic S3 keys, a quarantine path for bad records, a dead-letter queue and a replay tool.
- **AWS data platform:** Lambda, S3, Glue Data Catalog with partition projection, Athena, dbt.
- **Operations:** CloudWatch alarms and dashboard, failure drills with measured alert times, a runbook.
## Architecture
 
```mermaid
flowchart LR
    W[Wikimedia EventStreams<br/>recentchange SSE] --> I[Ingest Lambda<br/>every 5 min]
    EB[EventBridge schedule] --> I
    I <--> D[(DynamoDB<br/>checkpoint)]
    I --> R[(S3 raw/<br/>jsonl.gz, all wikis)]
    R -- S3 event --> P[Process Lambda<br/>validate, filter enwiki, dedupe]
    P --> S[(S3 silver/<br/>Parquet)]
    P --> Q[(S3 quarantine/<br/>bad records + reason)]
    P -. failures .-> DLQ[SQS dead-letter queue]
    S --> G[Glue Data Catalog<br/>partition projection]
    Q --> G
    G --> A[Athena workgroup]
    A <--> DBT[dbt: staging, fct_edits, aggregates]
    GH[GitHub Actions<br/>Terraform deploy + daily dbt] --> DBT
    CW[CloudWatch alarms + SNS email] -.-> I
    CW -.-> P
```
 
## Data layers
 
| Layer | Location | Format | Written by |
|---|---|---|---|
| Raw | `s3://…/raw/wikimedia_recentchange/` | gzipped JSON lines, all wikis, verbatim | Ingest Lambda |
| Silver | `s3://…/silver/recentchange/` | Parquet, English Wikipedia only, validated | Process Lambda |
| Quarantine | `s3://…/quarantine/recentchange/` | gzipped JSON lines with an error code and the original line | Process Lambda |
| Gold | Glue database `wiki_pipeline_dbt` | Parquet tables in Athena | dbt |
 
## Key design decisions
 
Full reasoning, tradeoffs and revisit conditions are in [DECISIONS.md](DECISIONS.md). The ones that matter most:
 
- **Scheduled micro-batch, not continuous streaming.** Always-on streaming services are not free on AWS. A Lambda resumes the live stream from a checkpoint every 5 minutes.
- **Write data first, then move the checkpoint, with keys derived from the checkpoint.** Retries overwrite instead of duplicating, and the worst case is a re-read, not a loss.
- **Raw stays complete; the English filter lives in silver.** The filter can change without losing history.
- **Quarantine instead of failing.** One bad record never fails a batch, and unknown event types surface as schema drift.
- **Glue tables in Terraform, no crawlers, partition projection.** The schema is reviewed in PRs, and a CI test checks it against the writer.
- **dbt rebuilds a lookback window with partition overwrite.** Reruns are idempotent and late events are absorbed.

![dbt lineage](docs/images/dbt_lineage_graph.png)

## Results
 
### 1. Human editing drives late-evening traffic surges, while bot share is highest before peak hours
* **Date range:** Nov 26, 2026 (20:00–23:00) and Dec 2, 2026 (03:00), queried with `event_date >= DATE '2026-11-25'`.
* **Trend:** Total Wikimedia edit volume surges in the late evening—peaking at `11,995` edits (21:00) and `11,731` edits (22:00) on Nov 26, compared to just `530` edits at 03:00 on Dec 2. As total volume rises, bot share declines from `42.7%` at 20:00 to `30.6%` at 22:00, indicating that evening spikes reflect active human participation rather than automated batch runs.
* **Takeaway:** Product and community initiatives aimed at live human editors (such as edit-a-thons, real-time review prompts, or onboarding campaigns) will reach peak organic engagement during late-evening hours rather than overnight windows.

```sql
SELECT event_date, event_hour, edits_total, round(bot_share * 100, 1) AS bot_pct
FROM wiki_pipeline_dbt.agg_hourly_bot_share
WHERE event_date >= date '2026-11-25'
ORDER BY event_date, event_hour;
```

### 2. Humans lead in edit frequency, while bots drive bulk net content expansion in the main namespace
* **Date range:** Nov 25 – Dec 2, 2026 (`event_date >= DATE '2026-11-25'`, main namespace only).
* **Trend:** Across `28,741` main-namespace edits, registered human editors account for `54.1%` of all revisions (`15,544` edits) with small incremental changes (`53.5` net bytes/edit). In contrast, registered bots make fewer revisions (`41.0%`, `11,772` edits) but generate **`68.1%` of net content added** (`2,065,096` of `3,031,704` bytes, or `175.4` net bytes/edit). Temporary accounts represent a minor share at `5.0%` of edits (`1,425`) and `4.5%` of net bytes (`135,444`).
* **Takeaway:** Wikimedia article growth follows a two-speed model—humans handle frequent, granular refinements while bots perform large-scale structured additions. Analytics and editorial teams should track edit counts and byte deltas separately so high-volume bot imports do not mask underlying human contributor engagement.

```sql
SELECT user_kind, is_bot, sum(edits) AS edits, sum(net_bytes) AS net_bytes
FROM wiki_pipeline_dbt.agg_edits_daily
WHERE event_date >= date '2026-11-25' AND is_main_namespace
GROUP BY 1, 2
ORDER BY edits DESC;
```
 
 ![Bot Edits](docs/images/bot_share_of_edits.png)
 
## Operations
 
- **Alarms (email via SNS):** ingest stalled, ingest errors, dead-letter queue not empty, quarantine spike.
- **Runbook:** [RUNBOOK.md](RUNBOOK.md) covers each alarm, replaying a date range, clearing the dead-letter queue and resetting the checkpoint.

![Pipeline dashboard](docs/images/cloudwatch_wiki_dashboard.png)

## Cost
 
Measured over 7 days (Nov 26,2026 to Dec 2, 2026), usage cost before credits:
 
| Item | Cost |
|---|---|
| Total AWS usage | 0 |
| Lambda | 0 |
| S3 (raw, silver, results) | 0 |
| Athena (data scanned - 148.2 MB) | 0 |
| DynamoDB, CloudWatch, Glue, SQS, SNS | 0 |
 
Guardrails: monthly budget alarm, Athena per-query scan cap (1 GB), S3 lifecycle expiry on raw and query results, short log retention, provisioned DynamoDB at the always-free size.
 
Note: AWS free accounts expire after six months unless upgraded to a paid plan. The stack is fully reproducible from this repo.
 
## Reproduce it
 
Prerequisites: an AWS account, AWS CLI v2 with a configured profile, Terraform 1.10 or newer, Python 3.12, and a GitHub repo.
 
**Values you must change for your own account:**
 
| Setting | Where | Why |
|---|---|---|
| `github_repo` | `terraform apply -var` in `infra/bootstrap` | Restricts the CI role to your repo |
| State bucket name | backend block in `infra/envs/dev/main.tf` | Includes your AWS account ID |
| `alert_email` | Terraform variable | Where alarm emails go |
| `user_agent` | `infra/envs/dev/ingest.tf` | Wikimedia asks for a descriptive contact |
| `sdk_pandas_layer_arn` | `infra/envs/dev/process.tf` | Version- and region-specific managed layer |
| `projection_start_date` | `infra/envs/dev/catalog.tf` | Earliest date Athena looks for partitions |
| `AWS_ROLE_ARN`, `LAKE_BUCKET` | GitHub Actions repository variables | Used by the workflows |
 
Steps:
 
1. `cd infra/bootstrap && terraform init && terraform apply -var="github_repo=jphan500/wikimedia-aws-pipeline"`. Note the two outputs.
2. Put the state bucket name into the backend block, and set the GitHub variables above.
3. In GitHub, set Pages to deploy from GitHub Actions.
4. Push to `main`. The Terraform workflow deploys the stack with the ingest schedule disabled.
5. Invoke the ingest Lambda once by hand and inspect the output, then set `ingest_enabled` to `true` and merge.
6. After a few hours of data, run the dbt workflow from the Actions tab.
**Teardown.** Terraform does not own everything:
 
1. Empty the lake bucket: `aws s3 rm s3://BUCKET --recursive`.
2. `terraform destroy` in `infra/envs/dev`.
3. Delete the dbt-created Glue database `wiki_pipeline_dbt` in the Glue console.
4. Empty the versioned state bucket (console: Empty bucket, which also removes versions), then `terraform destroy` in `infra/bootstrap`.

## Testing and CI
 
- **Unit tests (pytest):** SSE parsing, key determinism, validation and filtering, Parquet round-trip, and a contract test that fails if the Glue table definition drifts from the Parquet schema.
- **Lint and format:** ruff, `terraform fmt`, `terraform validate`.
- **Infrastructure:** plan on every pull request; apply on merge to `main`.
- **dbt:** not-null, unique, accepted-values and grain tests, source freshness, plus a reconciliation test that compares the fact table with silver. Runs daily.
- **Failure drills:** schema drift, a corrupt batch and a stalled schedule.

## Limitations
 
More detail in [DECISIONS.md](DECISIONS.md):
 
- This is micro-batch, not continuous streaming. It does not demonstrate Kafka, Flink or exactly-once processing at volume.
- It runs on a single environment in one region. The CI role is broader than least privilege.
- `user_kind` is a heuristic and may need updating as Wikimedia changes how anonymous editors appear.
- The deploy path has been verified on my account. 

## What I would change at scale
 
See the section in [DECISIONS.md](DECISIONS.md#what-i-would-change-at-scale). In short: a managed stream (Kinesis or MSK) in front of S3, Iceberg tables with merge-based incrementals, a dependency-aware orchestrator, separate accounts with least-privilege roles, and SLO-based alerting with paging.
 
## Repository layout
 
```
infra/bootstrap/   one-time stack: state bucket, GitHub OIDC role
infra/envs/dev/    main stack: lake, Lambdas, catalog, Athena, alarms
src/ingest/        ingest Lambda and SSE helpers
src/process/       processing Lambda, transform logic, Parquet writer
dbt/               staging, fact and aggregate models, tests, docs
tests/             unit and contract tests
scripts/           replay tool and drill helpers
.github/workflows/ Terraform, Python and dbt pipelines
```
 
## License
 
TODO: add a LICENSE file (MIT is a common choice for portfolio projects) and name it here.
 