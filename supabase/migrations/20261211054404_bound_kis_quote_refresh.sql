-- Transient scheduling state. After a database restart both schedules can start over.
create unlogged table portfolio_internal.kis_request_clock (
  singleton boolean primary key check (singleton),
  next_slot timestamptz not null
);
create table portfolio_internal.holding_quote_cursors (
  scope text primary key,
  last_id bigint not null
);

revoke all on portfolio_internal.kis_request_clock, portfolio_internal.holding_quote_cursors
  from public, anon, authenticated;
grant select, insert, update on portfolio_internal.kis_request_clock, portfolio_internal.holding_quote_cursors
  to service_role;

-- Reserve a start time without sleeping on a database connection. Refuse long queues.
create function public.reserve_kis_request(p_paper boolean, p_lead_ms integer default 25)
returns bigint language plpgsql security invoker set search_path = '' as $$
declare
  spacing interval := case when p_paper then interval '1250 ms' else interval '425 ms' end;
  earliest timestamptz := clock_timestamp() + least(greatest(p_lead_ms, 0), 1500) * interval '1 ms';
  slot timestamptz;
begin
  insert into portfolio_internal.kis_request_clock as c values (true, earliest + spacing)
  on conflict (singleton) do update
    set next_slot = greatest(c.next_slot, earliest) + spacing
    where c.next_slot < clock_timestamp() + interval '4 seconds'
  returning next_slot - spacing into slot;
  if slot is null then return -1; end if;
  return ceil(extract(epoch from slot) * 1000)::bigint;
end;
$$;
create function public.holding_quote_cursor(p_scope text, p_after bigint default null)
returns bigint language plpgsql security invoker set search_path = '' as $$
begin
  if p_after is not null then
    insert into portfolio_internal.holding_quote_cursors values (p_scope, p_after)
    on conflict (scope) do update set last_id = excluded.last_id;
  end if;
  return coalesce((select last_id from portfolio_internal.holding_quote_cursors where scope = p_scope), 0);
end;
$$;
revoke all on function public.reserve_kis_request(boolean,integer), public.holding_quote_cursor(text,bigint)
  from public, anon, authenticated;
grant execute on function public.reserve_kis_request(boolean,integer), public.holding_quote_cursor(text,bigint)
  to service_role;
