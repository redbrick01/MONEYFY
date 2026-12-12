create view public.holding_quote_candidates with (security_invoker = true) as
select h.id, h.asset_id, h.client_id, h.user_id, h.symbol, h.currency_code,
  h.exchange_code, h.current_price, h.market_updated_at, h.quote_checked_at,
  kind.asset_type,
  case
    when kind.asset_type = '코인' then 'continuous'
    when upper(btrim(h.currency_code)) = 'KRW'
      and upper(btrim(h.exchange_code)) in ('', 'KRX', 'KOSPI', 'KOSDAQ', 'KONEX') then 'KR'
    when upper(btrim(h.currency_code)) = 'USD'
      and upper(btrim(h.exchange_code)) in ('NAS', 'NYS', 'AMS', 'US') then 'US'
    else 'continuous'
  end as quote_market
from public.holdings_with_quote_checks h
join public.assets a on a.id = h.asset_id
cross join lateral (select coalesce(h.instrument_asset_type, a.asset_type) as asset_type) kind
where h.deleted_at is null and a.deleted_at is null and h.quantity > 0
  and kind.asset_type in ('주식', '펀드', '코인');

revoke all on public.holding_quote_candidates from public, anon, authenticated;
grant select on public.holding_quote_candidates to service_role;

-- Compare row versions without evaluating the per-holding quote JSON.
create function public.holding_price_read_revision(p_user_id uuid)
returns text language sql stable security invoker set search_path = '' as $$
  select md5(concat_ws(':', '1',
    (select q.xmin::text from public.holding_quote_checks q where q.user_id = p_user_id),
    (select string_agg(concat_ws(':', h.id, h.xmin::text, a.xmin::text), ',' order by h.id)
     from public.holdings h join public.assets a on a.id = h.asset_id
     where h.user_id = p_user_id and h.deleted_at is null and a.deleted_at is null and h.quantity > 0)
  ));
$$;

revoke all on function public.holding_price_read_revision(uuid) from public, anon, authenticated;
grant execute on function public.holding_price_read_revision(uuid) to service_role;
