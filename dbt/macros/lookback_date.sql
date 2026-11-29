-- Helper macros that return a date string (yyyy-mm-dd) N days before the run started.
-- The value is computed when dbt compiles the SQL, so Athena sees a literal and can
-- prune partitions. A date expression computed inside the query may not prune.
{% macro days_ago(n) -%}
{{- (run_started_at - modules.datetime.timedelta(days=n)).strftime('%Y-%m-%d') -}}
{%- endmacro %}

-- The start of the lookback window, optionally pushed back by extra days.
{% macro lookback_date(extra_days=0) -%}
{{- days_ago(var('lookback_days', 2) + extra_days) -}}
{%- endmacro %}