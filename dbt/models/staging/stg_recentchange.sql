-- Staging: a thin view over the silver table. Renames awkward columns (user, type, comment)
-- and derives event_date and user_kind. There is deliberately NO deduplication here: a window
-- function would stop Athena from pruning partitions when models filter on dt.
select
    event_id,
    event_ts,
    date(event_ts) as event_date,
    rc_id,
    wiki,
    type as event_type,
    namespace,
    title as page_title,
    "user" as user_name,
    case
        when regexp_like("user", '^(\d{1,3}\.){3}\d{1,3}$') then 'ip'
        when regexp_like("user", '^[0-9A-Fa-f]{0,4}(:[0-9A-Fa-f]{0,4}){2,7}$') then 'ip'
        when "user" like '~%' then 'temporary'
        else 'registered'
    end as user_kind,
    is_bot,
    is_minor,
    length_old,
    length_new,
    byte_delta,
    revision_old,
    revision_new,
    comment as edit_comment,
    _source_key as source_key,
    dt,
    hr
from {{ source('lake', 'silver_recentchange') }}