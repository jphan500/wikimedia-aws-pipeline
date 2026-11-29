-- Singular test (reconciliation): compares yesterday's fact table row count with the distinct
-- content-edit count in silver. Returns a row, and so fails, if they differ. This catches loss or
-- duplication between layers. An event's day can sit in either of two dt partitions, so both are read.
with silver as (

    select count(distinct event_id) as n
    from {{ source('lake', 'silver_recentchange') }}
    where dt in ('{{ days_ago(2) }}', '{{ days_ago(1) }}')
      and date(event_ts) = date '{{ days_ago(1) }}'
      and type in ('edit', 'new')

),

fct as (

    select count(*) as n
    from {{ ref('fct_edits') }}
    where event_date = date '{{ days_ago(1) }}'

)

select silver.n as silver_rows, fct.n as fact_rows
from silver
cross join fct
where silver.n <> fct.n