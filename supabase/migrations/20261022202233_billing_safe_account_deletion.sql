begin;
create table if not exists public.account_deletions (
  user_id uuid primary key,
  requested_at timestamptz not null default now()
);
alter table public.account_deletions enable row level security;
revoke all on public.account_deletions from public,anon,authenticated;
grant all on public.account_deletions to service_role;
commit;
