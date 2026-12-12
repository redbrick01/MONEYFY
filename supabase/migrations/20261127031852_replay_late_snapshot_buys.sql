-- Keep the captured rows for a corrected day so retries and edits can always
-- rebuild from the same baseline. A fresh capture supersedes this baseline.
create table private.snapshot_buy_replays (
  snapshot_id bigint primary key references public.daily_portfolio_snapshots(id) on delete cascade,
  captured_at timestamptz not null,
  original jsonb not null,
  applied jsonb not null
);
grant usage on schema private to service_role;
grant select, insert, update, delete on private.snapshot_buy_replays to service_role;

create function public.pending_snapshot_buys(p_user_id uuid)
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
    join public.assets a on a.id = coalesce(h.asset_id,c.asset_id) and a.user_id = p_user_id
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

create function public.apply_snapshot_buys(p_user_id uuid, p_id bigint, p_revision uuid,
  p_legs jsonb, p_original jsonb, p_header jsonb, p_items jsonb, p_holdings jsonb, p_cash jsonb)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare
  captured public.daily_portfolio_snapshots%rowtype;
begin
  select * into captured from public.daily_portfolio_snapshots
  where id=p_id and user_id=p_user_id for update;
  if not found or captured.sync_revision <> p_revision then return false; end if;
  perform public.replace_portfolio_snapshot(p_user_id,captured.snapshot_date,p_header,p_items,p_holdings,p_cash);
  update public.daily_portfolio_snapshots set created_at=captured.created_at where id=p_id;
  insert into private.snapshot_buy_replays values(p_id,captured.created_at,p_original,p_legs)
  on conflict(snapshot_id) do update set captured_at=excluded.captured_at,
    original=excluded.original, applied=excluded.applied;
  return true;
end $$;
revoke all on function public.pending_snapshot_buys(uuid), public.apply_snapshot_buys(uuid,bigint,uuid,jsonb,jsonb,jsonb,jsonb,jsonb,jsonb) from public,anon,authenticated;
grant execute on function public.pending_snapshot_buys(uuid), public.apply_snapshot_buys(uuid,bigint,uuid,jsonb,jsonb,jsonb,jsonb,jsonb,jsonb) to service_role;
