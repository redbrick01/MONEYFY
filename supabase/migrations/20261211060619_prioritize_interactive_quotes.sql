-- Both RPC versions share the same clock during a rolling deployment.
create function public.reserve_kis_request(p_paper boolean, p_lead_ms integer, p_interactive boolean)
returns bigint language plpgsql security invoker set search_path = '' as $$
declare
  spacing interval := case when p_paper then interval '1250 ms' else interval '425 ms' end;
  earliest timestamptz := clock_timestamp() + least(greatest(p_lead_ms, 0), 1500) * interval '1 ms';
  slot timestamptz;
begin
  insert into portfolio_internal.kis_request_clock as c values (true, earliest + spacing)
  on conflict (singleton) do update
    set next_slot = greatest(c.next_slot, earliest) + spacing
    where c.next_slot <= clock_timestamp() + case when p_interactive then interval '4 seconds' else spacing end
  returning next_slot - spacing into slot;
  if slot is null then
    if p_interactive then return -1; end if;
    select next_slot into slot from portfolio_internal.kis_request_clock where singleton;
    return -greatest(2, ceil(extract(epoch from slot - clock_timestamp()) * 1000)::bigint);
  end if;
  return ceil(extract(epoch from slot) * 1000)::bigint;
end;
$$;
revoke all on function public.reserve_kis_request(boolean, integer, boolean) from public, anon, authenticated;
grant execute on function public.reserve_kis_request(boolean, integer, boolean) to service_role;
