# Runbook
 
How to respond when something alerts, and how to run the routine operations. Replace `BUCKET` with the lake bucket name (`wiki-pipeline-lake-<account id>`). All commands assume `AWS_PROFILE` is set and the region is `us-east-2`.
 
## Alarm reference
 
| Alarm | What it means | First checks | Usual fix |
|---|---|---|---|
| `wiki-pipeline-ingest-no-data` | Fewer than 100 raw events were ingested in 30 minutes. The stream, the schedule or the ingest Lambda is down. | Is the EventBridge rule enabled? `aws logs tail /aws/lambda/wiki-pipeline-ingest --since 1h`. Is stream.wikimedia.org reachable? | Re-enable the rule if disabled. If the checkpoint is older than about a week (the stream's retention), delete the item in the checkpoint table; the next run restarts from 5 minutes back, leaving a gap. |
| `wiki-pipeline-ingest-errors` | The ingest Lambda failed 3 or more times in 15 minutes. | Tail the ingest logs. Common causes: HTTP 403 or 429 from Wikimedia, timeouts. | Usually self-heals on the next scheduled run. The checkpoint only moves after a successful S3 write, so nothing is lost. If it persists, check the User-Agent setting. |
| `wiki-pipeline-process-dlq-not-empty` | A raw batch failed processing after retries and its event is in the dead-letter queue. | Read the DLQ message (below) for the S3 key and the error. | Fix the cause (corrupt file, code bug, permissions), replay the affected date, then purge the queue. |
| `wiki-pipeline-quarantine-spike` | 10 or more records were quarantined in 5 minutes. Likely schema drift or a bad upstream change. | Query quarantine by error code for the date (below). | `unknown_type`: add the new type to `VALID_TYPES` and the schema if appropriate, add a test, deploy, replay the date range. Other codes: inspect `_raw` and fix the validation or accept the data loss deliberately. |
| Budget alert (email) | Monthly cost passed 80% of the budget. | Billing → Cost Explorer. Check Athena data scanned and S3 size. | Tighten lifecycle rules, cap queries, or stop the schedule. |
 
Recovery emails ("OK") are sent when an alarm clears.
 
## Procedures
 
### Inspect and clear the dead-letter queue
```bash
aws sqs get-queue-url --queue-name wiki-pipeline-process-dlq
aws sqs receive-message --queue-url URL --max-number-of-messages 1
# after the cause is fixed and the batch is replayed:
aws sqs purge-queue --queue-url URL
```
The message body contains the original S3 event (the failed batch's key) and the error.
 
### See what was quarantined
```sql
SELECT "_error", count(*) AS records
FROM wiki_pipeline.quarantine_recentchange
WHERE dt = 'YYYY-MM-DD'
GROUP BY 1
ORDER BY records DESC;
```
 
### Replay raw batches for a date range
Use after fixing a bug, changing validation or `TARGET_WIKI`, or to process batches that landed before the processor existed. It is safe to repeat: output keys are derived from input keys, and empty outputs are deleted.
```bash
python scripts/replay.py --bucket BUCKET --start-date 2026-11-25 --end-date 2026-11-26 --dry-run
python scripts/replay.py --bucket BUCKET --start-date 2026-11-25 --end-date 2026-11-26
```
Then rebuild the dbt layer over the same period, since incremental models only rebuild a short lookback window by default:
```bash
cd dbt
dbt run --vars '{lookback_days: 30}'
dbt test
```
 
### Reset the ingest checkpoint
Only needed if the checkpoint is older than the stream's retention (about a week) or corrupted. Delete the item in the DynamoDB table `wiki-pipeline-checkpoints` (console: Explore table items). The next run starts from 5 minutes back. Events in the gap are lost.
 
### Remove test data after a drill
```bash
aws s3 rm s3://BUCKET/ --recursive --exclude "*" --include "*dt=2026-11-21*" --include "*dt=2026-11-22*" --dryrun
# if the list looks right, run it again without --dryrun
```
 
### Pause or resume ingestion
```bash
aws events disable-rule --name wiki-pipeline-ingest-schedule
aws events enable-rule  --name wiki-pipeline-ingest-schedule
```
Pausing triggers the no-data alarm after about 30 minutes.
 