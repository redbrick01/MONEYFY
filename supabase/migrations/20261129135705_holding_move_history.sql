alter function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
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
  move record;
  holding_input record;
  expected_asset bigint;
  expected_assets jsonb := '{}'::jsonb;
  source_ids bigint[] := '{}';
  result jsonb;
begin
  -- Share the existing portfolio lock across validation and the write.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 0));

  for move in
    select event.client_id, event.occurred_at,
      count(line.client_id) as line_count,
      count(line.client_id) filter (where line.action = 'holding_move_out') as out_count,
      count(line.client_id) filter (where line.action = 'holding_move_in') as in_count,
      count(distinct line.holding_client_id) as holding_count,
      count(line.holding_client_id) as holding_reference_count,
      min(line.holding_client_id::text) as holding_client_id,
      max(asset.id) filter (where line.action = 'holding_move_out') as source_id,
      max(asset.id) filter (where line.action = 'holding_move_in') as destination_id
    from jsonb_to_recordset(coalesce(p_events, '[]'::jsonb)) as event(
      client_id uuid, kind text, occurred_at date, last_modified_at timestamptz, deleted_at timestamptz
    )
    left join jsonb_to_recordset(coalesce(p_lines, '[]'::jsonb)) as line(
      client_id uuid, event_client_id uuid, holding_client_id uuid, asset_client_id uuid,
      action text, deleted_at timestamptz
    ) on line.event_client_id = event.client_id and line.deleted_at is null
    left join public.assets asset on asset.user_id = p_user_id and asset.client_id = line.asset_client_id
    where event.kind = 'holding_move' and event.deleted_at is null
      and not exists (
        select 1 from public.transaction_events existing
        where existing.user_id = p_user_id and existing.client_id = event.client_id
      )
    group by event.client_id, event.occurred_at, event.last_modified_at
    order by event.occurred_at, event.last_modified_at, event.client_id
  loop
    if move.line_count <> 2 or move.out_count <> 1 or move.in_count <> 1
      or move.holding_count <> 1 or move.holding_reference_count <> 2
      or move.source_id is null or move.destination_id is null
      or move.source_id = move.destination_id
      or not exists (
        select 1 from jsonb_to_recordset(coalesce(p_holdings, '[]'::jsonb))
          as input(client_id uuid) where input.client_id = move.holding_client_id::uuid
      )
    then
      raise exception using errcode = '22023', message = 'invalid holding move';
    end if;

    expected_asset := (expected_assets ->> move.holding_client_id)::bigint;
    if expected_asset is null then
      select holding.asset_id into expected_asset
      from public.holdings holding
      where holding.user_id = p_user_id and holding.client_id = move.holding_client_id::uuid;
    end if;
    if expected_asset is not null and expected_asset <> move.source_id then
      return jsonb_build_object('ok', false, 'conflicts', jsonb_build_array(
        jsonb_build_object('table', 'holdings', 'client_id', move.holding_client_id,
          'reason', 'holding_asset_changed')
      ));
    end if;

    expected_assets := jsonb_set(expected_assets, array[move.holding_client_id], to_jsonb(move.destination_id));
    source_ids := array_append(source_ids, move.source_id);
  end loop;

  for holding_input in
    select input.client_id, input.asset_id, existing.asset_id as server_asset_id
    from jsonb_to_recordset(coalesce(p_holdings, '[]'::jsonb)) as input(client_id uuid, asset_id bigint)
    left join public.holdings existing on existing.user_id = p_user_id and existing.client_id = input.client_id
  loop
    expected_asset := coalesce(
      (expected_assets ->> holding_input.client_id::text)::bigint, holding_input.server_asset_id
    );
    if expected_asset is not null and expected_asset <> holding_input.asset_id then
      return jsonb_build_object('ok', false, 'conflicts', jsonb_build_array(
        jsonb_build_object('table', 'holdings', 'client_id', holding_input.client_id,
          'reason', 'holding_asset_changed')
      ));
    end if;
  end loop;

  result := private.sync_portfolio_state_atomic(p_user_id, p_holdings, p_cash_accounts, p_events, p_lines);
  if (result ->> 'ok')::boolean then
    -- An empty group uses its stored value as a fallback in snapshot capture.
    update public.assets asset
    set value = '0', change = '', quantity_value = '0개', average_value = '', updated_at = now()
    where asset.user_id = p_user_id and asset.id = any(source_ids)
      and not exists (
        select 1 from public.holdings holding
        where holding.user_id = p_user_id and holding.asset_id = asset.id and holding.deleted_at is null
      )
      and not exists (
        select 1 from public.cash_accounts cash
        where cash.user_id = p_user_id and cash.asset_id = asset.id and cash.deleted_at is null
      );
  end if;
  return result;
end;
$$;

revoke all on function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
  from public, anon, authenticated;
grant execute on function public.sync_portfolio_state_atomic(uuid, jsonb, jsonb, jsonb, jsonb)
  to service_role;

create or replace function public.pending_snapshot_buys(p_user_id uuid)
returns table(snapshot_id bigint, snapshot_date date, revision uuid, legs jsonb, original jsonb)
language sql stable security invoker set search_path = '' as $$
  with buys as (
    select e.id, e.occurred_at, e.created_at
    from public.transaction_events e
    where e.user_id = p_user_id and e.source = 'ledger' and e.deleted_at is null
      and exists (select 1 from public.transaction_lines b where b.event_id = e.id
        and b.user_id = p_user_id and b.action = 'buy' and b.quantity_delta > 0 and b.deleted_at is null)
  ), missing as (
    select s.id, jsonb_agg(jsonb_build_object(
      'asset_id', a.id, 'asset_client_id', a.client_id, 'asset_title', coalesce(nullif(a.alias,''),a.title),
      'asset_type', a.asset_type, 'holding_id', h.id, 'holding_client_id', h.client_id,
      'holding_name', h.name, 'holding_symbol', h.symbol, 'exchange', h.exchange_code,
      'currency_code', l.currency_code, 'quantity', l.quantity_delta, 'cost', l.cost_basis_delta,
      'cash_account_id', c.id, 'cash_account_client_id', c.client_id, 'cash_account_name', c.name,
      'note', c.note, 'balance', l.cash_delta) order by l.id) as legs
    from buys e join public.daily_portfolio_snapshots s on s.user_id = p_user_id
      and s.snapshot_date >= e.occurred_at and s.created_at < e.created_at
    join public.transaction_lines l on l.event_id = e.id and l.user_id = p_user_id and l.deleted_at is null
    left join public.holdings h on h.id = l.holding_id and h.user_id = p_user_id and l.action = 'buy'
    left join public.cash_accounts c on c.id = l.cash_account_id and c.user_id = p_user_id and l.cash_delta <> 0
    left join public.daily_portfolio_snapshot_holding_items captured
      on captured.snapshot_id = s.id and captured.holding_id = h.id
    left join lateral (
      select move_line.asset_id
      from public.transaction_lines move_line
      join public.transaction_events move_event on move_event.id = move_line.event_id
        and move_event.user_id = p_user_id and move_event.deleted_at is null
        and move_event.kind = 'holding_move'
      where move_line.user_id = p_user_id and move_line.holding_id = h.id
        and move_line.action = 'holding_move_in' and move_line.deleted_at is null
        and move_event.occurred_at <= s.snapshot_date
      order by move_event.occurred_at desc, move_event.last_modified_at desc, move_event.id desc
      limit 1
    ) moved on true
    join public.assets a on a.id = coalesce(captured.asset_id, moved.asset_id, c.asset_id, l.asset_id, h.asset_id)
      and a.user_id = p_user_id
    where h.id is not null or c.id is not null group by s.id
  )
  select s.id,s.snapshot_date,s.sync_revision,coalesce(m.legs,'[]'::jsonb),
    coalesce(r.original,jsonb_build_object(
      'exchange_rate',s.exchange_rate,
      'items',(select coalesce(jsonb_agg(i),'[]') from public.daily_portfolio_snapshot_items i where i.snapshot_id=s.id),
      'holdings',(select coalesce(jsonb_agg(h),'[]') from public.daily_portfolio_snapshot_holding_items h where h.snapshot_id=s.id),
      'cash',(select coalesce(jsonb_agg(c),'[]') from public.daily_portfolio_snapshot_cash_accounts c where c.snapshot_id=s.id)))
  from public.daily_portfolio_snapshots s left join missing m on m.id=s.id
  left join private.snapshot_buy_replays r on r.snapshot_id=s.id and r.captured_at=s.created_at
  where s.user_id=p_user_id and coalesce(m.legs,'[]'::jsonb) <> coalesce(r.applied,'[]'::jsonb)
  order by s.snapshot_date
$$;
