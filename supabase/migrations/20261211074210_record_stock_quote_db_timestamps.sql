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
  result jsonb;
begin
  if p_exp is null or p_exp <= extract(epoch from started)
      or not portfolio_internal.stock_quote_session_active(p_user,p_session) then
    return jsonb_build_object('active', false);
  end if;
  checked_ms := extract(epoch from clock_timestamp() - started) * 1000;
  if p_need_token then
    select access_token, expires_at into stored_token, expiry from public.api_tokens
    where provider = 'kis' and expires_at > clock_timestamp() + interval '1 minute';
  end if;
  if p_need_token and nullif(stored_token,'') is null then
    result := jsonb_build_object('active',true,'check_ms',checked_ms,'slot',null,'reserve_ms',0);
  else
    reserve_start := clock_timestamp();
    slot := public.reserve_kis_request(p_paper,p_lead_ms,true);
    result := jsonb_build_object('active',true,'check_ms',checked_ms,'slot',slot,
      'reserve_ms',extract(epoch from clock_timestamp()-reserve_start)*1000,
      'token',stored_token,'expiry',expiry);
  end if;
  return result || jsonb_build_object(
    'sql_ms',extract(epoch from clock_timestamp()-started)*1000,
    'tx_at_ms',extract(epoch from transaction_timestamp())*1000,
    'stmt_at_ms',extract(epoch from statement_timestamp())*1000,
    'entered_at_ms',extract(epoch from started)*1000,
    'return_at_ms',extract(epoch from clock_timestamp())*1000);
end;
$$;
