-- The service role may ask this yes/no question, without gaining SELECT on auth tables.
create function portfolio_internal.stock_quote_session_active(p_user uuid, p_session uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from auth.sessions s
    join auth.users u on u.id = s.user_id
    where s.id = p_session and s.user_id = p_user and u.deleted_at is null
      and (u.banned_until is null or u.banned_until <= statement_timestamp())
      and (s.not_after is null or s.not_after > statement_timestamp())
  );
$$;
revoke all on function portfolio_internal.stock_quote_session_active(uuid,uuid) from public, anon, authenticated;
grant execute on function portfolio_internal.stock_quote_session_active(uuid,uuid) to service_role;

create function public.reserve_stock_quote_slot(
  p_user uuid, p_session uuid, p_exp bigint, p_paper boolean, p_lead_ms integer, p_need_token boolean
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  started timestamptz := clock_timestamp();
  checked_ms numeric;
  stored_token text;
  expiry timestamptz;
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
      return jsonb_build_object('active',true,'check_ms',checked_ms,'slot',null);
    end if;
  end if;
  return jsonb_build_object('active',true,'check_ms',checked_ms,
    'slot',public.reserve_kis_request(p_paper,p_lead_ms,true),
    'token',stored_token,'expiry',expiry);
end;
$$;
revoke all on function public.reserve_stock_quote_slot(uuid,uuid,bigint,boolean,integer,boolean)
  from public, anon, authenticated;
grant execute on function public.reserve_stock_quote_slot(uuid,uuid,bigint,boolean,integer,boolean)
  to service_role;
