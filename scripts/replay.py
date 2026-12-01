"""Replay tool: re-run the processing Lambda over existing raw batches for a date range.

Use it to process batches that landed before the processor existed, or to reprocess after
changing validation rules or TARGET_WIKI. Safe to repeat: output keys are derived from input keys.
"""
import argparse
import json
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, timedelta
from urllib.parse import quote_plus

import boto3
from botocore.config import Config

RAW_PREFIX = "raw/wikimedia_recentchange/"


def daterange(start, end):
    day = start
    while day <= end:
        yield day
        day += timedelta(days=1)


def list_raw_keys(s3, bucket, days):
    paginator = s3.get_paginator("list_objects_v2")
    for day in days:
        prefix = f"{RAW_PREFIX}dt={day.isoformat()}/"
        for page in paginator.paginate(Bucket=bucket, Prefix=prefix):
            for obj in page.get("Contents", []):
                if obj["Key"].endswith(".jsonl.gz"):
                    yield obj["Key"]


def replay_one(lam, function, bucket, key):
    """Invoke the processor with a synthetic S3 event for one raw batch."""
    event = {"Records": [{"s3": {"bucket": {"name": bucket}, "object": {"key": quote_plus(key)}}}]}
    response = lam.invoke(
        FunctionName=function,
        InvocationType="RequestResponse",
        Payload=json.dumps(event).encode("utf-8"),
    )
    payload = json.loads(response["Payload"].read())
    if response.get("FunctionError"):
        raise RuntimeError(payload.get("errorMessage", "function error"))
    return payload[0] if payload else {}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bucket", required=True)
    parser.add_argument("--function", default="wiki-pipeline-process")
    parser.add_argument("--start-date", required=True, type=date.fromisoformat)
    parser.add_argument("--end-date", required=True, type=date.fromisoformat)
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--region", default="us-east-2")
    parser.add_argument("--dry-run", action="store_true", help="list batches, change nothing")
    args = parser.parse_args()

    session = boto3.Session(region_name=args.region)
    s3 = session.client("s3")
    lam = session.client("lambda", config=Config(read_timeout=120, retries={"max_attempts": 0}))

    days = daterange(args.start_date, args.end_date)
    keys = list(list_raw_keys(s3, args.bucket, days))
    print(f"Found {len(keys)} raw batches from {args.start_date} to {args.end_date}")
    if args.dry_run or not keys:
        return 0

    totals = {"read": 0, "silver": 0, "quarantined": 0, "filtered_out": 0, "duplicates": 0}
    failures = []
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        futures = {
            pool.submit(replay_one, lam, args.function, args.bucket, key): key for key in keys
        }
        for done, future in enumerate(as_completed(futures), start=1):
            key = futures[future]
            try:
                stats = future.result()
                for name in totals:
                    totals[name] += stats.get(name, 0)
            except Exception as exc:  # report every failure instead of stopping at the first
                failures.append((key, str(exc)))
            if done % 25 == 0 or done == len(keys):
                print(f"  {done}/{len(keys)} batches done")

    print("Totals:", json.dumps(totals))
    if failures:
        print(f"{len(failures)} failures:")
        for key, message in failures:
            print(f"  {key}: {message}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())