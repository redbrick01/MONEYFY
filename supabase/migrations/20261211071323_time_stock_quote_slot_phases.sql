-- Calculate the next grant after the conflicting clock row is locked.
create or replace function public.reserve_kis_request(p_paper boolean, p_lead_ms integer, p_interactive boolean)
returns bigint language plpgsql security invoker set search_path = '' as $$
declare
  spacing interval := case when p_paper then interval '1250 ms' else interval '425 ms' end;
  lead_time interval := least(greatest(p_lead_ms, 0), 1500) * interval '1 ms';
  slot timestamptz;
begin
  insert into portfolio_internal.kis_request_clock as c values (true, clock_timestamp() + lead_time + spacing)
  on conflict (singleton) do update
    set next_slot = greatest(c.next_slot, clock_timestamp() + lead_time) + spacing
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

create or replace function public.reserve_stock_quote_slot(
  p_user uuid, p_session uuid, p_exp bigint, p_paper boolean, p_lead_ms integer, p_need_token boolean
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  started timestamptz := clock_timestamp();
  checked_ms numeric;
  stored_token text;
  expiry timestamptz;
  reserve_start timestamptz;
  slot bigint;
begin
  if p_exp is null or p_exp <= extract(epoch from started)
      or not portfolio_internal.stock_quote_session_active(p_user,p_session) then
    return jsonb_build_object('active', false);
  end if;
  checked_ms := extract(epoch from clock_timestamp() - started) * 1000;
  if p_need_token then
    select access_token, expires_at into stored_token, expiry from public.api_tokens
    where provider = 'kis' and expires_at > clock_timestamp() + interval '1 minute';
    if nullif(stored_token,'') is null then
      return jsonb_build_object('active',true,'check_ms',checked_ms,'slot',null,
        'reserve_ms',0,'sql_ms',extract(epoch from clock_timestamp() - started)*1000);
    end if;
  end if;
  reserve_start := clock_timestamp();
  slot := public.reserve_kis_request(p_paper,p_lead_ms,true);
  return jsonb_build_object('active',true,'check_ms',checked_ms,'slot',slot,
    'reserve_ms',extract(epoch from clock_timestamp()-reserve_start)*1000,
    'sql_ms',extract(epoch from clock_timestamp()-started)*1000,
    'token',stored_token,'expiry',expiry);
end;
$$;
