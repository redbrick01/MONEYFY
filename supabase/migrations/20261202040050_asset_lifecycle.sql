alter table public.assets
  add column closed_at timestamptz,
  add column last_closed_at timestamptz;

create function private.guard_asset_lifecycle()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if new.closed_at is not distinct from old.closed_at
     and new.deleted_at is not distinct from old.deleted_at then
    return new;
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(old.user_id::text, 0));

  if new.deleted_at is not null and old.deleted_at is null and (
    exists (select 1 from public.holdings h where h.user_id = old.user_id and h.asset_id = old.id) or
    exists (select 1 from public.cash_accounts c where c.user_id = old.user_id and c.asset_id = old.id) or
    exists (select 1 from public.transaction_lines l where l.user_id = old.user_id and l.asset_id = old.id) or
    exists (select 1 from public.daily_portfolio_snapshot_items s
      where s.user_id = old.user_id and (s.asset_id = old.id or s.asset_client_id = old.client_id)) or
    exists (select 1 from public.daily_portfolio_snapshot_holding_items s
      where s.user_id = old.user_id and (s.asset_id = old.id or s.asset_client_id = old.client_id)) or
    exists (select 1 from public.daily_portfolio_snapshot_cash_accounts s
      where s.user_id = old.user_id and (s.asset_id = old.id or s.asset_client_id = old.client_id))
  ) then
    raise exception 'asset_has_history' using errcode = '23514';
  end if;

  if new.closed_at is not null and old.closed_at is null and (
    (abs(old.valuation_krw) > 0.000000000001
      and not exists (select 1 from public.holdings h
        where h.user_id = old.user_id and h.asset_id = old.id and h.deleted_at is null)
      and not exists (select 1 from public.cash_accounts c
        where c.user_id = old.user_id and c.asset_id = old.id and c.deleted_at is null)) or
    exists (select 1 from public.holdings h
      where h.user_id = old.user_id and h.asset_id = old.id and h.deleted_at is null
        and abs(h.quantity) > 0.000000000001) or
    exists (select 1 from public.cash_accounts c
      where c.user_id = old.user_id and c.asset_id = old.id and c.deleted_at is null
        and abs(c.balance) > 0.000000000001)
  ) then
    raise exception 'asset_has_balance' using errcode = '23514', constraint = 'asset_has_balance';
  end if;

  if new.closed_at is not null and new.closed_at is distinct from old.closed_at then
    new.last_closed_at := new.closed_at;
  end if;
  return new;
end;
$$;

create trigger guard_asset_lifecycle
before update of closed_at, deleted_at on public.assets
for each row execute function private.guard_asset_lifecycle();

-- The hosted project denies direct table access to authenticated callers.
-- This RPC authorizes the owner explicitly and exposes only lifecycle status.
create function public.set_asset_closed(
  p_client_id uuid,
  p_closed boolean,
  p_expected_closed_at timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner_id uuid := auth.uid();
  asset_row public.assets%rowtype;
  rejected_constraint text;
begin
  if owner_id is null or p_closed is null then
    raise exception 'invalid_asset_lifecycle_request' using errcode = '22023';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(owner_id::text, 0));
  select * into asset_row from public.assets a
  where a.user_id = owner_id and a.client_id = p_client_id and a.deleted_at is null
  for update;
  if not found then
    return jsonb_build_object('status', 'conflict', 'closed_at', null);
  end if;
  if (asset_row.closed_at is not null) = p_closed then
    return jsonb_build_object('status', 'applied', 'closed_at', asset_row.closed_at);
  end if;
  if asset_row.closed_at is distinct from p_expected_closed_at then
    return jsonb_build_object('status', 'conflict', 'closed_at', asset_row.closed_at);
  end if;
  begin
    update public.assets set closed_at = case when p_closed then now() end
    where user_id = owner_id and id = asset_row.id
    returning closed_at into asset_row.closed_at;
  exception when check_violation then
    get stacked diagnostics rejected_constraint = constraint_name;
    if rejected_constraint <> 'asset_has_balance' then raise; end if;
    return jsonb_build_object('status', 'has_balance', 'closed_at', asset_row.closed_at);
  end;
  return jsonb_build_object('status', 'applied', 'closed_at', asset_row.closed_at);
end;
$$;

revoke all on function public.set_asset_closed(uuid, boolean, timestamptz) from public, anon;
grant execute on function public.set_asset_closed(uuid, boolean, timestamptz) to authenticated;

create function private.guard_closed_asset_write()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  owner_id uuid;
  refs bigint[];
  closed_assets jsonb;
begin
  if tg_op = 'DELETE' then
    owner_id := old.user_id;
  else
    owner_id := new.user_id;
  end if;

  if tg_op = 'UPDATE' then
    -- Quote refreshes and identical ledger retries do not alter activity.
    if tg_table_name = 'holdings' and
       (to_jsonb(old) - array['last_modified_at', 'updated_at', 'current_price',
        'market_updated_at', 'quote_checked_at', 'sort_order', 'cost_basis_krw',
        'average_price_krw', 'average_purchase_fx_rate', 'valuation_krw']) =
       (to_jsonb(new) - array['last_modified_at', 'updated_at', 'current_price',
        'market_updated_at', 'quote_checked_at', 'sort_order', 'cost_basis_krw',
        'average_price_krw', 'average_purchase_fx_rate', 'valuation_krw']) then
      return new;
    end if;
    if (to_jsonb(old) - array['last_modified_at', 'updated_at', 'sort_order']) =
       (to_jsonb(new) - array['last_modified_at', 'updated_at', 'sort_order']) then
      return new;
    end if;
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(owner_id::text, 0));

  case tg_table_name
    when 'holdings', 'cash_accounts' then
      refs := array[
        case when tg_op <> 'INSERT' then old.asset_id end,
        case when tg_op <> 'DELETE' then new.asset_id end
      ];
    when 'transaction_lines' then
      select array_agg(distinct ids.asset_id) into refs
      from (
        select l.asset_id from (values
          (case when tg_op <> 'INSERT' then old.asset_id end),
          (case when tg_op <> 'DELETE' then new.asset_id end)) l(asset_id)
        union all
        select h.asset_id from public.holdings h where h.user_id = owner_id and h.id in (
          case when tg_op <> 'INSERT' then old.holding_id end,
          case when tg_op <> 'DELETE' then new.holding_id end)
        union all
        select c.asset_id from public.cash_accounts c where c.user_id = owner_id and c.id in (
          case when tg_op <> 'INSERT' then old.cash_account_id end,
          case when tg_op <> 'DELETE' then new.cash_account_id end)
      ) ids;
    when 'transaction_events' then
      select array_agg(distinct ids.asset_id) into refs
      from public.transaction_lines l
      left join public.holdings h on h.id = l.holding_id and h.user_id = owner_id
      left join public.cash_accounts c on c.id = l.cash_account_id and c.user_id = owner_id
      cross join lateral unnest(array[l.asset_id, h.asset_id, c.asset_id]) ids(asset_id)
      where l.user_id = owner_id and l.event_id = old.id and l.deleted_at is null;
  end case;

  select jsonb_object_agg(a.client_id, a.closed_at) into closed_assets
  from public.assets a
  where a.user_id = owner_id and a.id = any(refs)
    and a.client_id is not null and a.closed_at is not null;
  if closed_assets is not null then
    raise exception 'asset_closed' using errcode = '22023', detail = closed_assets::text;
  end if;
  if tg_table_name in ('holdings', 'cash_accounts') and exists (
    select 1 from public.assets a
    where a.user_id = owner_id and a.id = any(refs) and a.deleted_at is not null
  ) then
    raise exception 'asset_deleted' using errcode = '22023';
  end if;

  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

create trigger guard_closed_asset_holding
before insert or update on public.holdings
for each row execute function private.guard_closed_asset_write();
create trigger guard_closed_asset_cash_account
before insert or update on public.cash_accounts
for each row execute function private.guard_closed_asset_write();
create trigger guard_closed_asset_transaction_line
before insert or update on public.transaction_lines
for each row execute function private.guard_closed_asset_write();
create trigger guard_closed_asset_transaction_event
before update on public.transaction_events
for each row execute function private.guard_closed_asset_write();

revoke all on function private.guard_asset_lifecycle(), private.guard_closed_asset_write() from public, anon, authenticated;

create or replace function public.snapshot_target_users()
returns table(user_id uuid) language sql stable security invoker set search_path = '' as $$
  select distinct a.user_id from public.assets a where a.deleted_at is null and a.closed_at is null
$$;

-- A live capture cannot replace an existing historical capture with a version
-- missing a since-closed group. Historical trade replay uses the original RPC.
create function public.capture_active_portfolio_snapshot(
  p_user_id uuid, p_snapshot_date date, p_header jsonb,
  p_items jsonb, p_holdings jsonb, p_cash_accounts jsonb
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  existing_id bigint;
  captured_at timestamptz;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_user_id::text, 0));
  select s.id, s.created_at into existing_id, captured_at
  from public.daily_portfolio_snapshots s
  where s.user_id = p_user_id and s.snapshot_date = p_snapshot_date;

  if exists (
    select 1 from public.daily_portfolio_snapshot_items item
    join public.assets a on a.id = item.asset_id and a.user_id = p_user_id
    where item.snapshot_id = existing_id
      and (a.closed_at is not null or captured_at <= a.last_closed_at)
  ) then
    return jsonb_build_object('snapshot_id', existing_id, 'created', false);
  end if;

  -- Recheck the live asset set after taking the portfolio lock.
  if exists (
    select a.id from public.assets a
    where a.user_id = p_user_id and a.deleted_at is null and a.closed_at is null
    except select item.asset_id from jsonb_to_recordset(p_items) as item(asset_id bigint)
  ) or exists (
    select item.asset_id from jsonb_to_recordset(p_items) as item(asset_id bigint)
    except select a.id from public.assets a
    where a.user_id = p_user_id and a.deleted_at is null and a.closed_at is null
  ) then
    raise exception 'snapshot_asset_status_changed' using errcode = '40001';
  end if;

  return jsonb_build_object(
    'snapshot_id', public.replace_portfolio_snapshot(
      p_user_id, p_snapshot_date, p_header, p_items, p_holdings, p_cash_accounts
    ),
    'created', true
  );
end;
$$;

revoke all on function public.capture_active_portfolio_snapshot(uuid,date,jsonb,jsonb,jsonb,jsonb)
  from public, anon, authenticated;
grant execute on function public.capture_active_portfolio_snapshot(uuid,date,jsonb,jsonb,jsonb,jsonb)
  to service_role;
