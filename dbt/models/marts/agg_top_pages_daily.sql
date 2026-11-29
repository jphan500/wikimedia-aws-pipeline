-- The 50 most edited main-namespace pages per day, ranked by number of edits.
with page_edits as (

    select
        event_date,
        page_title,
        count(*) as edits,
        count(distinct user_name) as distinct_users,
        sum(byte_delta) as net_bytes
    from {{ ref('fct_edits') }}
    where namespace = 0
    {% if is_incremental() %}
      and event_date >= date '{{ lookback_date() }}'
    {% endif %}
    group by event_date, page_title

),

ranked as (

    select
        *,
        row_number() over (partition by event_date order by edits desc, page_title) as rank_in_day
    from page_edits

)

select
    page_title,
    edits,
    distinct_users,
    net_bytes,
    rank_in_day,
    event_date
from ranked
where rank_in_day <= 50