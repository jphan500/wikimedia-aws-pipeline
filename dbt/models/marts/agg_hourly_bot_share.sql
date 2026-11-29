-- Edits per hour and the share made by bots, for the bot-vs-human analysis.
select
    hour(event_ts) as event_hour,
    count(*) as edits_total,
    count_if(is_bot) as edits_bot,
    cast(count_if(is_bot) as double) / count(*) as bot_share,
    event_date
from {{ ref('fct_edits') }}
{% if is_incremental() %}
where event_date >= date '{{ lookback_date() }}'
{% endif %}
group by 1, 5