create schema portfolio_internal;

-- The legacy invoker RPC keeps its existing permissions and behavior.
grant usage on schema portfolio_internal to public;

create function portfolio_internal.recompute_asset_metrics(
  target_user_id uuid, target_asset_ids bigint[]
)
returns integer
language plpgsql
security invoker
set search_path = ''
AS $$
declare
  affected_rows integer := 0;
  locked_asset_id bigint;
begin
  -- Serialize quote and FX revaluations for the same asset. Read holdings and
  -- the latest FX rate after locking, so the later writer sees both changes.
  for locked_asset_id in
    select a.id from public.assets a
    where a.deleted_at is null
      and (target_user_id is null or a.user_id = target_user_id)
      and (target_asset_ids is null or a.id = any(target_asset_ids))
    order by a.id
  loop
    perform pg_advisory_xact_lock(hashtextextended('moneyfy.asset.metrics:' || locked_asset_id, 0));
  end loop;

  with latest_rate as (
    select coalesce(
      (
        select er.rate
        from public.exchange_rates er
        where er.currency_pair = 'USD/KRW'
        order by er.recorded_at desc, er.id desc
        limit 1
      ),
      1.0
    ) as usd_krw
  ),
  holding_agg as (
    select
      h.asset_id,
      sum(
        case
          when coalesce(h.cost_basis_krw, 0) > 0
            then h.cost_basis_krw
          else h.quantity * h.average_price
        end
      ) as purchase_krw,
      sum(
        (h.quantity * h.current_price) *
        case
          when upper(coalesce(h.currency_code, 'KRW')) = 'USD'
            then lr.usd_krw
          else 1.0
        end
      ) as valuation_krw
    from public.holdings h
    cross join latest_rate lr
    where h.deleted_at is null
      and (target_user_id is null or h.user_id = target_user_id)
      and (target_asset_ids is null or h.asset_id = any(target_asset_ids))
    group by h.asset_id
  ),
  computed as (
    select
      a.id as asset_id,
      coalesce(ha.purchase_krw, 0)::double precision as purchase_krw,
      coalesce(ha.valuation_krw, 0)::double precision as valuation_krw,
      (coalesce(ha.valuation_krw, 0) - coalesce(ha.purchase_krw, 0))::double precision as profit_krw,
      (
        case
          when coalesce(ha.purchase_krw, 0) = 0 then 0
          else ((coalesce(ha.valuation_krw, 0) - coalesce(ha.purchase_krw, 0)) / ha.purchase_krw) * 100
        end
      )::double precision as profit_rate
    from public.assets a
    left join holding_agg ha on ha.asset_id = a.id
    where a.deleted_at is null
      and (target_user_id is null or a.user_id = target_user_id)
      and (target_asset_ids is null or a.id = any(target_asset_ids))
  ), formatted as (
    select c.*,
      case
        when c.valuation_krw < 0
          then '-₩' || to_char(abs(round(c.valuation_krw))::numeric, 'FM999,999,999,999,999,990')
        else '₩' || to_char(round(c.valuation_krw)::numeric, 'FM999,999,999,999,999,990')
      end as value,
      (case when c.profit_rate >= 0 then '+' else '' end) ||
        to_char(round(c.profit_rate::numeric, 1), 'FM999999999990.0') || '%' as change
    from computed c
  )
  update public.assets a
  set
    purchase_krw = c.purchase_krw,
    valuation_krw = c.valuation_krw,
    profit_krw = c.profit_krw,
    profit_rate = c.profit_rate,
    value = c.value,
    change = c.change,
    metrics_updated_at = now()
  from formatted c
  where a.id = c.asset_id
    and (target_asset_ids is null
      or (a.purchase_krw, a.valuation_krw, a.profit_krw, a.profit_rate, a.value, a.change)
        is distinct from (c.purchase_krw, c.valuation_krw, c.profit_krw, c.profit_rate, c.value, c.change));

  get diagnostics affected_rows = row_count;
  return affected_rows;
end;
$$;

create or replace function public.recompute_asset_metrics(target_user_id uuid default null)
returns integer
language sql
security invoker
set search_path = ''
as $$
  select portfolio_internal.recompute_asset_metrics(target_user_id, null::bigint[])
$$;

create or replace function public.apply_holding_quote_batch(p_user_id uuid, p_quotes jsonb)
returns jsonb language plpgsql security invoker set search_path = ''
as $$
declare
  previous_checks jsonb;
  accepted jsonb;
  next_checks jsonb;
  refreshed integer;
  changed integer;
  changed_assets bigint[];
  recomputed integer := 0;
begin
  insert into public.holding_quote_checks(user_id) values (p_user_id)
    on conflict do nothing;
  select checks into strict previous_checks from public.holding_quote_checks
    where user_id = p_user_id for update;

  with eligible as materialized (
    select h.id, h.current_price, public.holding_quote_check_key(h) as key,
           q.price, q.checked_at, h.current_price is null or abs(h.current_price - q.price) >= 0.000001 as changed
    from jsonb_to_recordset(p_quotes) as q(id bigint, asset_id bigint, symbol text,
      currency_code text, exchange_code text, price float8, checked_at timestamptz)
    join public.holdings h on h.id = q.id and h.asset_id = q.asset_id
      and h.symbol = q.symbol and h.currency_code = q.currency_code and h.exchange_code = q.exchange_code
    where h.user_id = p_user_id and h.deleted_at is null and h.quantity > 0 and q.price > 0
      and q.checked_at > coalesce(greatest(h.market_updated_at,
        (previous_checks -> public.holding_quote_check_key(h) ->> 'at')::timestamptz), '-infinity')
  ), updated as (
    update public.holdings h set current_price = e.price, market_updated_at = e.checked_at
    from eligible e where e.changed and h.id = e.id and h.user_id = p_user_id
      and public.holding_quote_check_key(h) = e.key and h.deleted_at is null and h.quantity > 0
      and h.current_price is not distinct from e.current_price
      and (h.market_updated_at is null or h.market_updated_at < e.checked_at)
    returning h.id, h.asset_id
  )
  select coalesce(jsonb_object_agg(e.key, jsonb_build_object(
      'at', e.checked_at, 'price', case when e.changed then e.price else e.current_price end)), '{}'),
    count(*), count(u.id), array_agg(distinct u.asset_id) filter (where u.id is not null)
  into accepted, refreshed, changed, changed_assets
  from eligible e left join updated u on e.id = u.id where not e.changed or u.id is not null;

  if refreshed > 0 then
    -- Retain failures from previous runs and prune deleted or repurposed positions.
    select coalesce(jsonb_object_agg(k.key, previous_checks -> k.key), '{}') || accepted
    into next_checks from (
      select public.holding_quote_check_key(h) as key from public.holdings h
      where h.user_id = p_user_id and h.deleted_at is null and h.quantity > 0
    ) k where previous_checks ? k.key and not accepted ? k.key;
    update public.holding_quote_checks set checks = next_checks where user_id = p_user_id;
  end if;
  if changed_assets is not null then
    recomputed := portfolio_internal.recompute_asset_metrics(p_user_id, changed_assets);
  end if;
  return jsonb_build_object('updated', changed, 'refreshed', refreshed, 'recomputed', recomputed);
end
$$;

-- Exchange rates are shared across portfolios. Revalue USD holdings using
-- the effective latest rate, including when it changes without a quote.
create function portfolio_internal.revalue_usd_assets()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  usd_assets bigint[];
begin
  select array_agg(distinct h.asset_id) into usd_assets
  from public.holdings h
  join public.assets a on a.id = h.asset_id
  where h.deleted_at is null and a.deleted_at is null
    and upper(h.currency_code) = 'USD' and h.quantity <> 0;

  if usd_assets is not null then
    perform portfolio_internal.recompute_asset_metrics(null, usd_assets);
  end if;
  return null;
end
$$;

revoke all on function portfolio_internal.revalue_usd_assets() from public;

create trigger exchange_rates_revalue_usd_assets
after insert or update or delete on public.exchange_rates
for each statement execute function portfolio_internal.revalue_usd_assets();

-- A cron dispatch ends before its asynchronous Edge request finishes.
-- The lease covers the entire refresh and outlasts the 150-second Free worker.
create table portfolio_internal.holding_quote_refresh_lease (
  singleton boolean primary key default true check (singleton),
  token uuid,
  expires_at timestamptz not null default '-infinity'
);

insert into portfolio_internal.holding_quote_refresh_lease default values;

revoke all on table portfolio_internal.holding_quote_refresh_lease from public, anon, authenticated;
grant select, update on table portfolio_internal.holding_quote_refresh_lease to service_role;

create function public.acquire_holding_quote_refresh()
returns uuid
language sql
security invoker
set search_path = ''
as $$
  update portfolio_internal.holding_quote_refresh_lease
  set token = gen_random_uuid(), expires_at = clock_timestamp() + interval '3 minutes'
  where singleton and expires_at <= clock_timestamp()
  returning token
$$;

create function public.release_holding_quote_refresh(p_token uuid)
returns void
language sql
security invoker
set search_path = ''
as $$
  update portfolio_internal.holding_quote_refresh_lease
  set token = null, expires_at = '-infinity'
  where singleton and token = p_token
$$;

revoke all on function public.acquire_holding_quote_refresh() from public, anon, authenticated;
revoke all on function public.release_holding_quote_refresh(uuid) from public, anon, authenticated;
grant execute on function public.acquire_holding_quote_refresh() to service_role;
grant execute on function public.release_holding_quote_refresh(uuid) to service_role;
