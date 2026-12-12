-- Disposable DB only. Do not modify the live scheduler clock.
begin;
do $$
declare
  uid uuid := gen_random_uuid();
  sid uuid := gen_random_uuid();
  exp bigint := extract(epoch from now())::bigint + 3600;
  fn regprocedure := 'public.reserve_stock_quote_slots(uuid,uuid,bigint,boolean,integer,boolean,integer)'::regprocedure;
  result jsonb;
  grants bigint[];
begin
  if has_function_privilege('anon',fn,'execute') or has_function_privilege('authenticated',fn,'execute')
    or not has_function_privilege('service_role',fn,'execute') then raise exception 'Batch grants'; end if;
  insert into auth.users(id) values(uid);
  insert into auth.sessions(id,user_id) values(sid,uid);
  delete from portfolio_internal.kis_request_clock;
  delete from public.api_tokens where provider='kis';
  if public.reserve_stock_quote_slots(uid,sid,exp,false,25,true,4)->>'slot' is not null then
    raise exception 'Reserved without token';
  end if;
  if public.reserve_stock_quote_slots(uid,sid,0,false,25,false,4)->>'active' <> 'false'
    or public.reserve_stock_quote_slots(gen_random_uuid(),sid,exp,false,25,false,4)->>'active' <> 'false'
    or exists(select from portfolio_internal.kis_request_clock) then raise exception 'Invalid session'; end if;
  begin
    perform public.reserve_stock_quote_slots(uid,sid,exp,false,25,false,5);
    raise exception 'Unbounded batch';
  exception when invalid_parameter_value then null;
  end;
  result := public.reserve_stock_quote_slots(uid,sid,exp,false,25,false,4);
  select array_agg(x::bigint) into grants from jsonb_array_elements_text(result->'slots') x;
  if cardinality(grants) is distinct from 4 or grants[1] <= 0 then raise exception 'Missing grants'; end if;
  for i in 2..4 loop
    if grants[i]-grants[i-1] < 425 then raise exception 'Overlapping grants'; end if;
  end loop;
  if public.reserve_kis_request(false,25,true) < grants[4]+425 then raise exception 'Clock mismatch'; end if;
  delete from portfolio_internal.kis_request_clock;
  result := public.reserve_stock_quote_slots(uid,sid,exp,true,25,false,4);
  if (result->'slots'->>3)::bigint - (result->'slots'->>0)::bigint < 3750 then raise exception 'Paper spacing'; end if;
  if public.reserve_stock_quote_slots(uid,sid,exp,true,25,false,2)->'slots' <> '[-1,-1]'::jsonb then raise exception 'Queue full'; end if;
end $$;
rollback;
