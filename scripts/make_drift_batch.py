"""Builds a raw batch where 20 records have an unknown event type, simulating schema drift."""
import gzip
import json

good = {
    "id": 1, "type": "edit", "namespace": 0, "title": "Test", "user": "Alice",
    "bot": False, "minor": False, "length": {"old": 100, "new": 150},
    "revision": {"old": 1, "new": 2}, "wiki": "enwiki", "comment": "drill",
}
lines = [
    json.dumps({**good, "meta": {"id": f"drift-{i}", "dt": "2026-11-21T00:00:00Z"}, "type": "wikilove"})
    for i in range(20)
]
with gzip.open("batch_drift.jsonl.gz", "wt", encoding="utf-8") as f:
    f.write("\n".join(lines) + "\n")