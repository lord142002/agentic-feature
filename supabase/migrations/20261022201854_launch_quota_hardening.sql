-- Additive launch hardening. Apply in one transaction after reviewing plan caps.
-- No customer rows are removed and existing allowances are preserved.
begin;
alter table public.usage add column if not exists route_calls integer not null default 0;
alter table public.plan_limits add column if not exists route_calls integer not null default 0;
update public.plan_limits set route_calls = case plan when 'alpha' then 500 when 'sigma' then 5000 when 'omega' then 15000 end
  where plan in ('alpha','sigma','omega');

create table if not exists public.usage_requests (
  user_id uuid not null references auth.users(id) on delete cascade,
  month text not null,
  request_key text not null,
  counter text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key (user_id, month, request_key, counter)
);
alter table public.usage_requests enable row level security;
revoke all on public.usage_requests from public, anon, authenticated;
grant all on public.usage_requests to service_role;
create index if not exists usage_requests_created_idx on public.usage_requests(created_at);

create or replace function public.consume_usage(p_user uuid, p_month text, p_counter text, p_amount integer default 1)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_plan text;
  v_used bigint;
  v_limit bigint;
  v_bonus bigint;
begin
  if p_user is null or p_month is distinct from to_char(now() at time zone 'UTC', 'YYYY-MM')
     or p_counter is null or p_counter not in ('asks','deep_tasks','dictation_seconds','searches','screen_help','tts_chars','route_calls')
     or p_amount is null or p_amount < 0 then
    raise exception 'invalid usage request' using errcode = '22023';
  end if;
  select case when plan <> 'alpha' and plan_expires_at is not null and plan_expires_at <= now()
              then 'alpha' else plan end
    into v_plan from public.profiles where id = p_user;
  if v_plan is null then raise exception 'profile not found'; end if;
  insert into public.usage(user_id, month) values(p_user, p_month)
    on conflict(user_id, month) do nothing;
  execute format('select %I from public.usage where user_id = $1 and month = $2 for update', p_counter)
    into v_used using p_user, p_month;
  execute format('select %I from public.plan_limits where plan = $1', p_counter)
    into v_limit using v_plan;
  select coalesce(sum(amount),0) into v_bonus from public.bonus_credits
    where user_id = p_user and counter = p_counter and (expires_at is null or expires_at > now());
  v_used := coalesce(v_used,0);
  v_limit := greatest(coalesce(v_limit,0) + v_bonus,0);
  if v_used + p_amount > v_limit or (p_amount = 0 and v_used >= v_limit) then
    return jsonb_build_object('allowed',false,'plan',v_plan,'used',v_used,'limit',v_limit);
  end if;
  execute format('update public.usage set %I = %I + $1 where user_id = $2 and month = $3', p_counter,p_counter)
    using p_amount,p_user,p_month;
  return jsonb_build_object('allowed',true,'plan',v_plan,'used',v_used+p_amount,'limit',v_limit);
end;
$$;
revoke all on function public.consume_usage(uuid,text,text,integer) from public,anon,authenticated;
grant execute on function public.consume_usage(uuid,text,text,integer) to service_role;

-- Serializes identical deliveries before charging; never stores prompts/audio.
create or replace function public.consume_usage_once(p_user uuid, p_month text, p_counter text, p_amount integer, p_request_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_result jsonb;
begin
  if p_request_key is null or length(p_request_key) not between 1 and 200 then
    raise exception 'invalid request key' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_user::text || ':' || p_month || ':' || p_request_key || ':' || p_counter,0));
  select result into v_result from public.usage_requests
    where user_id=p_user and month=p_month and request_key=p_request_key and counter=p_counter;
  if found then return v_result || jsonb_build_object('duplicate',true); end if;
  v_result := public.consume_usage(p_user,p_month,p_counter,p_amount);
  if (v_result->>'allowed')::boolean then
    insert into public.usage_requests(user_id,month,request_key,counter,result)
      values(p_user,p_month,p_request_key,p_counter,v_result);
  end if;
  return v_result;
end;
$$;
revoke all on function public.consume_usage_once(uuid,text,text,integer,text) from public,anon,authenticated;
grant execute on function public.consume_usage_once(uuid,text,text,integer,text) to service_role;
commit;
