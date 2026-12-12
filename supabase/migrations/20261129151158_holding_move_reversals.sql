alter table public.transaction_events add column related_move_client_id uuid;

create index transaction_events_related_move_idx
  on public.transaction_events (user_id, related_move_client_id)
  where related_move_client_id is not null;

create unique index transaction_events_one_exact_holding_reversal
  on public.transaction_events (user_id, related_move_client_id)
  where kind = 'holding_reversal' and deleted_at is null;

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
  reversal_ids uuid[] := '{}';
  reversal record;
  original record;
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
        when 'holding_reversal' then 'holding_reversal_out'
        when 'holding_return' then 'holding_return_out'
        else 'holding_move_out' end as is_out,
        line.action = case event.kind
        when 'holding_split' then 'holding_split_in'
        when 'holding_merge' then 'holding_merge_in'
        when 'holding_reversal' then 'holding_reversal_in'
        when 'holding_return' then 'holding_return_in'
        else 'holding_move_in' end as is_in
    ) direction
    left join public.assets asset on asset.user_id = p_user_id and asset.client_id = line.asset_client_id
    where event.kind in ('holding_move', 'holding_split', 'holding_merge', 'holding_reversal', 'holding_return') and event.deleted_at is null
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

    if move.kind in ('holding_reversal', 'holding_return') then
      reversal_ids := array_append(reversal_ids, move.client_id);
    end if;

    if move.kind = 'holding_move' or (
      move.kind in ('holding_reversal', 'holding_return')
      and move.source_holding = move.destination_holding
    ) then
      if move.source_holding <> move.destination_holding or (
        move.kind <> 'holding_move' and (move.source is distinct from 'history_display'
          or move.financial_line_count <> 0
          or coalesce(move.out_quantity, 0) <> 0 or coalesce(move.in_quantity, 0) <> 0
          or coalesce(move.out_cost, 0) <> 0 or coalesce(move.in_cost, 0) <> 0
          or coalesce(move.out_source_cost, 0) <> 0 or coalesce(move.in_source_cost, 0) <> 0)
      ) then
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
        if move.kind = 'holding_merge' and not exists (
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
    -- Both events can arrive in one offline batch. Validate after the ledger
    -- write, while the original and return are visible in the same transaction.
    for reversal in
      select event.id, event.kind, event.last_modified_at, input.related_move_client_id,
        outgoing.holding_id as donor_id, incoming.holding_id as receiver_id,
        outgoing.asset_id as from_asset_id, incoming.asset_id as to_asset_id,
        incoming.currency_code, incoming.quantity_delta, incoming.cost_basis_delta,
        incoming.cost_basis_source_delta
      from jsonb_to_recordset(coalesce(p_events, '[]'::jsonb))
        as input(client_id uuid, related_move_client_id uuid)
      join public.transaction_events event on event.user_id = p_user_id and event.client_id = input.client_id
      join public.transaction_lines outgoing on outgoing.event_id = event.id and outgoing.user_id = p_user_id
        and outgoing.action = event.kind || '_out' and outgoing.deleted_at is null
      join public.transaction_lines incoming on incoming.event_id = event.id and incoming.user_id = p_user_id
        and incoming.action = event.kind || '_in' and incoming.deleted_at is null
      where input.client_id = any(reversal_ids)
      order by event.last_modified_at, event.id
    loop
      select event.id, event.kind, event.occurred_at, event.last_modified_at,
        outgoing.holding_id as origin_id, incoming.holding_id as moved_holding_id,
        outgoing.asset_id as source_asset_id, incoming.asset_id as destination_asset_id,
        incoming.currency_code, incoming.quantity_delta, incoming.cost_basis_delta,
        incoming.cost_basis_source_delta
      into original
      from public.transaction_events event
      join public.transaction_lines outgoing on outgoing.event_id = event.id and outgoing.user_id = p_user_id
        and outgoing.action = event.kind || '_out' and outgoing.deleted_at is null
      join public.transaction_lines incoming on incoming.event_id = event.id and incoming.user_id = p_user_id
        and incoming.action = event.kind || '_in' and incoming.deleted_at is null
      where event.user_id = p_user_id and event.client_id = reversal.related_move_client_id
        and event.kind in ('holding_move','holding_split','holding_merge')
        and event.deleted_at is null;

      if not found or original.moved_holding_id is distinct from reversal.donor_id
        or original.destination_asset_id is distinct from reversal.from_asset_id
        or original.source_asset_id is distinct from reversal.to_asset_id
        or original.currency_code is distinct from reversal.currency_code
        or reversal.last_modified_at < original.last_modified_at
        or (original.kind <> 'holding_move' and original.origin_id is distinct from reversal.receiver_id)
        or (original.kind = 'holding_move' and reversal.kind = 'holding_reversal'
          and original.origin_id is distinct from reversal.receiver_id)
      then
        raise exception using errcode = '22023', message = 'invalid original holding move';
      end if;

      if original.kind = 'holding_move' and reversal.donor_id <> reversal.receiver_id
        and not exists (
          select 1 from public.holdings donor
          join public.holdings receiver on receiver.user_id = donor.user_id and receiver.id = reversal.receiver_id
          where donor.user_id = p_user_id and donor.id = reversal.donor_id
            and donor.currency_code = receiver.currency_code and upper(btrim(donor.symbol)) <> ''
            and upper(btrim(donor.symbol)) = upper(btrim(receiver.symbol))
            and upper(btrim(donor.exchange_code)) = upper(btrim(receiver.exchange_code))
            and (donor.currency_code <> 'USD' or btrim(donor.exchange_code) <> '')
        )
      then
        raise exception using errcode = '22023', message = 'holding return instrument mismatch';
      end if;

      if exists (
        select 1 from public.transaction_events prior
        where prior.user_id = p_user_id and prior.related_move_client_id = reversal.related_move_client_id
          and prior.deleted_at is null and (prior.kind = 'holding_reversal' or reversal.kind = 'holding_reversal')
      ) then
        raise exception using errcode = '22023', message = 'holding move already reversed or returned';
      end if;

      if reversal.kind = 'holding_reversal' then
        if reversal.quantity_delta is distinct from original.quantity_delta
          or reversal.cost_basis_delta is distinct from original.cost_basis_delta
          or reversal.cost_basis_source_delta is distinct from original.cost_basis_source_delta
          or exists (
            select 1 from public.transaction_lines line
            join public.transaction_events event on event.id = line.event_id and event.user_id = p_user_id
            where line.user_id = p_user_id and line.holding_id in (original.origin_id, original.moved_holding_id)
              and event.id not in (original.id, reversal.id) and event.source <> 'record_only'
              and (
                event.kind in ('holding_move','holding_split','holding_merge','holding_reversal','holding_return')
                or ((line.quantity_delta <> 0 or line.cost_basis_delta <> 0 or line.cost_basis_source_delta <> 0)
                  and not (line.action = 'opening_quantity' and event.occurred_at = '1900-01-01'))
              )
              and (event.last_modified_at between original.last_modified_at and reversal.last_modified_at
                or (line.last_modified_at > original.last_modified_at
                  and line.last_modified_at < reversal.last_modified_at)
                or (event.occurred_at > original.occurred_at
                  and event.last_modified_at <= reversal.last_modified_at))
          )
        then
          raise exception using errcode = '22023', message = 'exact holding reversal no longer available';
        end if;
      elsif original.kind <> 'holding_move' and reversal.quantity_delta + coalesce((
        select sum(line.quantity_delta) from public.transaction_events prior
        join public.transaction_lines line on line.event_id = prior.id and line.user_id = p_user_id
          and line.deleted_at is null and line.action = 'holding_return_in'
        where prior.user_id = p_user_id and prior.related_move_client_id = reversal.related_move_client_id
          and prior.kind = 'holding_return' and prior.deleted_at is null
      ), 0) > original.quantity_delta + 0.000000000001 then
        raise exception using errcode = '22023', message = 'holding return exceeds original movement';
      end if;

      update public.transaction_events
      set related_move_client_id = reversal.related_move_client_id
      where id = reversal.id and user_id = p_user_id;
    end loop;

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
