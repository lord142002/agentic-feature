-- Run after schema.sql in the SAME transaction, replacing COMMIT with this
-- test and ROLLBACK. The disposable fixture is never committed or emailed.
do $$
declare
  u uuid := gen_random_uuid();
  m text := to_char(now() at time zone 'UTC','YYYY-MM');
  cap integer;
  r jsonb;
begin
  insert into auth.users(id,email,raw_user_meta_data,raw_app_meta_data,created_at,updated_at)
    values(u,u::text || '@example.invalid','{}','{}',now(),now());
  insert into public.profiles(id,plan,plan_expires_at) values(u,'alpha',null)
    on conflict(id) do update set plan='alpha',plan_expires_at=null;
  select tts_chars into cap from public.plan_limits where plan='alpha';
  r := public.consume_usage(u,m,'tts_chars',cap-1);
  if not (r->>'allowed')::boolean then raise exception 'reservation failed'; end if;
  r := public.consume_usage(u,m,'tts_chars',2);
  if (r->>'allowed')::boolean then raise exception 'overspend allowed'; end if;
  r := public.consume_usage(u,m,'tts_chars',1);
  if not (r->>'allowed')::boolean then raise exception 'exact boundary rejected'; end if;
  r := public.consume_usage(u,m,'tts_chars',0);
  if (r->>'allowed')::boolean then raise exception 'exhausted quota allowed'; end if;
  r := public.consume_usage_once(u,m,'asks',1,'fixture');
  r := public.consume_usage_once(u,m,'asks',1,'fixture');
  if not (r->>'duplicate')::boolean or (select asks from public.usage where user_id=u and month=m) <> 1
    then raise exception 'duplicate charged'; end if;
  update public.profiles set plan='omega',plan_expires_at=now()-interval '1 day' where id=u;
  r := public.consume_usage(u,m,'deep_tasks',0);
  if r->>'plan' <> 'alpha' then raise exception 'expired plan accepted'; end if;
  if has_function_privilege('anon','public.consume_usage_once(uuid,text,text,integer,text)','execute')
     or has_function_privilege('authenticated','public.consume_usage(uuid,text,text,integer)','execute')
    then raise exception 'public quota access'; end if;
end;
$$;
select 'quota boundary, duplicate, expiry and privileges checks passed; fixture rolled back' as result;
rollback;
