-- Singular test: fails if any recent event is timestamped more than an hour in the future.
-- A failure means a clock or timestamp-parsing problem upstream.
select event_id, event_ts
from {{ ref('fct_edits') }}
where event_date >= date '{{ lookback_date(3) }}'
  and event_ts > cast(date_add('hour', 1, current_timestamp) as timestamp)