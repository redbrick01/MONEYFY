-- Reuse the current session guard and the same global clock as single reads.
create function public.reserve_stock_quote_slots(
  p_user uuid, p_session uuid, p_exp bigint, p_paper boolean,
  p_lead_ms integer, p_need_token boolean, p_count integer
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  result jsonb;
  slots bigint[];
  started timestamptz;
begin
  if p_count is null or p_count not between 2 and 4 then
    raise exception 'Invalid quote batch size' using errcode = '22023';
  end if;
  result := public.reserve_stock_quote_slot(
    p_user, p_session, p_exp, p_paper, p_lead_ms, p_need_token
  );
  if result->>'active' is distinct from 'true' or result->>'slot' is null then
    return result;
  end if;
  started := clock_timestamp();
  slots := array[(result->>'slot')::bigint];
  for i in 2..p_count loop
    slots := array_append(slots, public.reserve_kis_request(p_paper, p_lead_ms, true));
  end loop;
  return result || jsonb_build_object(
    'slots', slots,
    'reserve_ms', (result->>'reserve_ms')::numeric + extract(epoch from clock_timestamp()-started)*1000,
    'sql_ms', extract(epoch from clock_timestamp())*1000 - (result->>'entered_at_ms')::numeric,
    'return_at_ms', extract(epoch from clock_timestamp())*1000
  );
end;
$$;
revoke all on function public.reserve_stock_quote_slots(uuid,uuid,bigint,boolean,integer,boolean,integer)
  from public, anon, authenticated;
grant execute on function public.reserve_stock_quote_slots(uuid,uuid,bigint,boolean,integer,boolean,integer)
  to service_role;
