create or replace function public.sync_portfolio_state_atomic(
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
  expected_destination_asset bigint;
  expected_assets jsonb := '{}'::jsonb;
  source_ids bigint[] := '{}';
  split_destinations uuid[] := '{}';
  result jsonb;
begin
  -- Share the existing portfolio lock across validation and the write.
  perform pg_advisory_xact_lock(hashtextextended(p_user_id::text, 0));

  for move in
    select event.client_id, event.occurred_at, event.kind, event.source,
      count(line.client_id) as line_count,
      count(line.client_id) filter (where direction.is_out) as out_count,
      count(line.client_id) filter (where direction.is_in) as in_count,
      min(line.holding_client_id::text) filter (where direction.is_out) as source_holding,
      min(line.holding_client_id::text) filter (where direction.is_in) as destination_holding,
      max(asset.id) filter (where direction.is_out) as source_id,
      max(asset.id) filter (where direction.is_in) as destination_id,
      max(line.quantity_delta) filter (where direction.is_out) as out_quantity,
      max(line.quantity_delta) filter (where direction.is_in) as in_quantity,
      max(line.cost_basis_delta) filter (where direction.is_out) as out_cost,
      max(line.cost_basis_delta) filter (where direction.is_in) as in_cost,
      max(line.cost_basis_source_delta) filter (where direction.is_out) as out_source_cost,
      max(line.cost_basis_source_delta) filter (where direction.is_in) as in_source_cost,
      count(distinct line.currency_code) as currency_count,
      max(upper(btrim(line.currency_code))) as move_currency,
      count(line.client_id) filter (
        where line.cash_account_client_id is not null
          or coalesce(line.cash_delta, 0) <> 0 or coalesce(line.realized_pnl, 0) <> 0
          or coalesce(line.gross_amount, 0) <> 0 or coalesce(line.fee_amount, 0) <> 0
          or coalesce(line.tax_amount, 0) <> 0
      ) as financial_line_count
    from jsonb_to_recordset(coalesce(p_events, '[]'::jsonb)) as event(
      client_id uuid, kind text, source text, occurred_at date,
      last_modified_at timestamptz, deleted_at timestamptz
    )
    left join jsonb_to_recordset(coalesce(p_lines, '[]'::jsonb)) as line(
      client_id uuid, event_client_id uuid, holding_client_id uuid, asset_client_id uuid,
      action text, deleted_at timestamptz, currency_code text, cash_account_client_id uuid,
      quantity_delta double precision, cost_basis_delta double precision,
      cost_basis_source_delta double precision, cash_delta double precision,
      realized_pnl double precision, gross_amount double precision,
      fee_amount double precision, tax_amount double precision
    ) on line.event_client_id = event.client_id and line.deleted_at is null
    cross join lateral (
      select line.action = case event.kind
        when 'holding_split' then 'holding_split_out'
        when 'holding_merge' then 'holding_merge_out'
        else 'holding_move_out' end as is_out,
        line.action = case event.kind
        when 'holding_split' then 'holding_split_in'
        when 'holding_merge' then 'holding_merge_in'
        else 'holding_move_in' end as is_in
    ) direction
    left join public.assets asset on asset.user_id = p_user_id and asset.client_id = line.asset_client_id
    where event.kind in ('holding_move', 'holding_split', 'holding_merge') and event.deleted_at is null
      and not exists (
        select 1 from public.transaction_events existing
        where existing.user_id = p_user_id and existing.client_id = event.client_id
      )
    group by event.client_id, event.occurred_at, event.last_modified_at, event.kind, event.source
    order by event.occurred_at, event.last_modified_at, event.client_id
  loop
    if move.line_count <> 2 or move.out_count <> 1 or move.in_count <> 1
      or move.source_holding is null or move.destination_holding is null
      or move.source_id is null or move.destination_id is null
      or move.source_id = move.destination_id
      or exists (
        select 1
        from unnest(array[move.source_holding, move.destination_holding]) leg(client_id)
        where not exists (
          select 1 from jsonb_to_recordset(coalesce(p_holdings, '[]'::jsonb))
            as input(client_id uuid) where input.client_id = leg.client_id::uuid
        )
      )
    then
      raise exception using errcode = '22023', message = 'invalid holding move';
    end if;

    expected_asset := (expected_assets ->> move.source_holding)::bigint;
    if expected_asset is null then
      select holding.asset_id into expected_asset
      from public.holdings holding
      where holding.user_id = p_user_id and holding.client_id = move.source_holding::uuid;
    end if;
    if expected_asset is not null and expected_asset <> move.source_id then
      return jsonb_build_object('ok', false, 'conflicts', jsonb_build_array(
        jsonb_build_object('table', 'holdings', 'client_id', move.source_holding,
          'reason', 'holding_asset_changed')
      ));
    end if;

    if move.kind = 'holding_move' then
      if move.source_holding <> move.destination_holding then
        raise exception using errcode = '22023', message = 'invalid whole holding move';
      end if;
      source_ids := array_append(source_ids, move.source_id);
    else
      if move.source_holding = move.destination_holding
        or move.source is distinct from 'ledger'
        or move.financial_line_count <> 0 or move.currency_count <> 1
        or not coalesce(
          move.in_quantity > 0 and move.in_quantity < 'Infinity'::double precision
          and move.out_quantity = -move.in_quantity
          and move.in_cost >= 0 and move.in_cost < 'Infinity'::double precision
          and move.out_cost = -move.in_cost
          and move.in_source_cost >= 0 and move.in_source_cost < 'Infinity'::double precision
          and move.out_source_cost = -move.in_source_cost, false
        )
      then
        raise exception using errcode = '22023', message = 'invalid holding quantity and basis transfer';
      end if;
      expected_assets := jsonb_set(expected_assets, array[move.source_holding], to_jsonb(move.source_id));

      if move.kind = 'holding_split' then
        if expected_assets ? move.destination_holding
          or exists (
            select 1 from public.holdings holding
            where holding.user_id = p_user_id and holding.client_id = move.destination_holding::uuid
          )
        then
          raise exception using errcode = '22023', message = 'invalid partial holding move';
        end if;
        split_destinations := array_append(split_destinations, move.destination_holding::uuid);
      else
        expected_destination_asset := (expected_assets ->> move.destination_holding)::bigint;
        if expected_destination_asset is null then
          select holding.asset_id into expected_destination_asset
          from public.holdings holding
          where holding.user_id = p_user_id and holding.client_id = move.destination_holding::uuid
            and holding.deleted_at is null;
        end if;
        if expected_destination_asset is not null and expected_destination_asset <> move.destination_id then
          return jsonb_build_object('ok', false, 'conflicts', jsonb_build_array(
            jsonb_build_object('table', 'holdings', 'client_id', move.destination_holding,
              'reason', 'holding_asset_changed')
          ));
        end if;

        -- The client and server use the same instrument identity. Domestic
        -- holdings in the market catalog can have an empty exchange code.
        if not exists (
          with inputs as (
            select client_id, upper(btrim(symbol)) as symbol,
              upper(btrim(currency_code)) as currency_code, upper(btrim(coalesce(exchange_code, ''))) as exchange_code
            from jsonb_to_recordset(coalesce(p_holdings, '[]'::jsonb)) as holding(
              client_id uuid, symbol text, currency_code text, exchange_code text
            )
          )
          select 1 from inputs source
          join inputs destination on destination.client_id = move.destination_holding::uuid
            and destination.symbol = source.symbol
            and destination.currency_code = source.currency_code
            and destination.exchange_code = source.exchange_code
          where source.client_id = move.source_holding::uuid and source.symbol <> ''
            and source.currency_code = move.move_currency
            and (source.currency_code <> 'USD' or source.exchange_code <> '')
        ) then
          raise exception using errcode = '22023', message = 'holding merge instrument mismatch';
        end if;
      end if;
    end if;
    expected_assets := jsonb_set(expected_assets, array[move.destination_holding], to_jsonb(move.destination_id));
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
    -- Another device can add the same instrument before a pending split arrives.
    if exists (
      select 1
      from public.holdings moved
      join public.holdings other on other.user_id = moved.user_id
        and other.asset_id = moved.asset_id and other.id <> moved.id
        and other.deleted_at is null and other.currency_code = moved.currency_code
      where moved.user_id = p_user_id and moved.client_id = any(split_destinations)
        and moved.deleted_at is null
        and case
          when btrim(moved.symbol) = '' or btrim(other.symbol) = ''
            then lower(btrim(moved.name)) = lower(btrim(other.name))
          else upper(btrim(moved.symbol)) = upper(btrim(other.symbol))
        end
    ) then
      raise exception using errcode = '22023', message = 'partial holding move destination already has the instrument';
    end if;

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
