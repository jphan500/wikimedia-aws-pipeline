-- Daily rollup of content edits by namespace type (main vs other), user kind and bot flag.
-- Each run rebuilds the last N days; insert_overwrite replaces whole event_date partitions.
select
    namespace = 0 as is_main_namespace,
    user_kind,
    is_bot,
    count(*) as edits,
    count_if(event_type = 'new') as new_pages,
    count(distinct user_name) as distinct_users,
    sum(case when byte_delta > 0 then byte_delta else 0 end) as bytes_added,
    sum(case when byte_delta < 0 then -byte_delta else 0 end) as bytes_removed,
    sum(byte_delta) as net_bytes,
    event_date
from {{ ref('fct_edits') }}
{% if is_incremental() %}
where event_date >= date '{{ lookback_date() }}'
{% endif %}
group by 1, 2, 3, 10