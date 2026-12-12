-- Run in a disposable database or as a single rollback-only transaction.
begin;
do $$
declare
  uid uuid := gen_random_uuid(); sid uuid := gen_random_uuid();
  exp bigint := extract(epoch from now())::bigint + 3600;
  fn regprocedure := 'public.reserve_stock_quote_slot(uuid,uuid,bigint,boolean,integer,boolean)'::regprocedure;
  guard regprocedure := 'portfolio_internal.stock_quote_session_active(uuid,uuid)'::regprocedure;
  grant_result jsonb;
begin
  if has_function_privilege('anon',fn,'execute') or has_function_privilege('authenticated',fn,'execute')
     or has_function_privilege('anon',guard,'execute') or has_function_privilege('authenticated',guard,'execute')
     or not has_function_privilege('service_role',fn,'execute') then raise exception 'Unexpected grants'; end if;
  insert into auth.users(id) values(uid);
  insert into auth.sessions(id,user_id) values(sid,uid);
  grant_result := public.reserve_stock_quote_slot(uid,sid,exp,false,25,false);
  if grant_result->>'active' is distinct from 'true' then raise exception 'Active'; end if;
  if not (grant_result ?& array['tx_at_ms','stmt_at_ms','entered_at_ms','return_at_ms'])
     or (grant_result->>'tx_at_ms')::numeric > (grant_result->>'stmt_at_ms')::numeric
     or (grant_result->>'stmt_at_ms')::numeric > (grant_result->>'entered_at_ms')::numeric
     or (grant_result->>'entered_at_ms')::numeric > (grant_result->>'return_at_ms')::numeric then
    raise exception 'Missing or unordered database timestamps';
  end if;
  if not (grant_result ?& array['check_ms','reserve_ms','sql_ms'])
     or (grant_result->>'sql_ms')::numeric <
        (grant_result->>'check_ms')::numeric + (grant_result->>'reserve_ms')::numeric then
    raise exception 'Incomplete slot timing';
  end if;
  if public.reserve_stock_quote_slot(gen_random_uuid(),sid,exp,false,25,false) <> '{"active":false}'::jsonb then raise exception 'Wrong owner'; end if;
  if public.reserve_stock_quote_slot(uid,sid,0,false,25,false) <> '{"active":false}'::jsonb then raise exception 'Expired JWT'; end if;
  update auth.users set banned_until=now()+interval '1 hour' where id=uid;
  if public.reserve_stock_quote_slot(uid,sid,exp,false,25,true) <> '{"active":false}'::jsonb then raise exception 'Ban'; end if;
  update auth.users set banned_until=null, deleted_at=now() where id=uid;
  if public.reserve_stock_quote_slot(uid,sid,exp,false,25,true) <> '{"active":false}'::jsonb then raise exception 'Deleted'; end if;
  update auth.users set deleted_at=null where id=uid;
  update auth.sessions set not_after=now()-interval '1 minute' where id=sid;
  if public.reserve_stock_quote_slot(uid,sid,exp,false,25,true) <> '{"active":false}'::jsonb then raise exception 'Expired session'; end if;
  delete from auth.sessions where id=sid;
  if public.reserve_stock_quote_slot(uid,sid,exp,false,25,true) <> '{"active":false}'::jsonb then raise exception 'Logged out'; end if;
end $$;
rollback;
