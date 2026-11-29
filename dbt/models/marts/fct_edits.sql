-- Fact table: one row per content edit (edit or new page) on English Wikipedia.
-- Incremental: each run rebuilds the last N event_date partitions (N = lookback_days), so late
-- or boundary-duplicated events get corrected. Dedup happens here, AFTER the date filter,
-- so Athena only reads the partitions it needs.
with src as (

    select *
    from {{ ref('stg_recentchange') }}
    where event_type in ('edit', 'new')
    {% if is_incremental() %}
      -- Batches are partitioned by the day their FIRST event arrived, so an event_date can live
      -- in the previous day's dt partition: read one extra day of dt, keep only wanted event_dates.
      and dt >= '{{ lookback_date(1) }}'
      and event_date >= date '{{ lookback_date() }}'
    {% endif %}

),

deduped as (

    select
        *,
        row_number() over (partition by event_id order by source_key) as rn
    from src

)

select
    event_id,
    event_ts,
    rc_id,
    wiki,
    event_type,
    namespace,
    page_title,
    user_name,
    user_kind,
    is_bot,
    is_minor,
    byte_delta,
    revision_new,
    event_date
from deduped
where rn = 1