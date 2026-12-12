alter table public.holdings add column instrument_asset_type text
  check (instrument_asset_type <> '현금' and btrim(instrument_asset_type) <> '');

-- Keep the existing view's column order and append the instrument type.
do $$
declare
  holding_columns text;
begin
  select string_agg(format('h.%I', attname), ', ' order by attnum)
  into holding_columns
  from pg_catalog.pg_attribute
  where attrelid = 'public.holdings_with_quote_checks'::regclass
    and attnum > 0 and not attisdropped and attname <> 'quote_checked_at';

  execute format($view$
    create or replace view public.holdings_with_quote_checks
    with (security_invoker = true) as
    select %s, greatest(h.market_updated_at,
      case when (q.checks -> public.holding_quote_check_key(h) ->> 'price')::float8 = h.current_price
        then (q.checks -> public.holding_quote_check_key(h) ->> 'at')::timestamptz end
    ) as quote_checked_at, h.instrument_asset_type
    from public.holdings h left join public.holding_quote_checks q on q.user_id = h.user_id
  $view$, holding_columns);
end;
$$;

alter function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
  rename to sync_portfolio_state_with_moves;
alter function public.sync_portfolio_state_with_moves(uuid, jsonb, jsonb, jsonb, jsonb)
  set schema private;

create function public.sync_portfolio_state_atomic(
  p_user_id uuid,
  p_holdings jsonb,
  p_cash_accounts jsonb,
  p_events jsonb,
  p_lines jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = pg_catalog, pg_temp
as $$
declare
  result jsonb;
begin
  result := private.sync_portfolio_state_with_moves(
    p_user_id, p_holdings, p_cash_accounts, p_events, p_lines
  );
  if (result ->> 'ok')::boolean then
    update public.holdings holding
    set instrument_asset_type = input.instrument_asset_type
    from jsonb_to_recordset(coalesce(p_holdings, '[]'::jsonb))
      as input(client_id uuid, instrument_asset_type text)
    where holding.user_id = p_user_id
      and holding.client_id = input.client_id
      and (result -> 'accepted_holding_client_ids') ? input.client_id::text
      and input.instrument_asset_type is not null
      and holding.instrument_asset_type is null;
  end if;
  return result;
end;
$$;

revoke all on function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
  to service_role;
