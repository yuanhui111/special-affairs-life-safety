alter table public.tasks
  add column if not exists title text,
  add column if not exists task_grade text,
  add column if not exists spirit_grade text,
  add column if not exists recommended_grade text,
  add column if not exists lead_responsible text,
  add column if not exists introduction text,
  add column if not exists objective text,
  add column if not exists known_risks text,
  add column if not exists action_requirements text,
  add column if not exists report_requirements text,
  add column if not exists reward_description text;

alter table public.bounties
  add column if not exists claimed_by_fp text,
  add column if not exists expires_at timestamptz,
  add column if not exists requirements text;

create table if not exists public.limited_events (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  title text not null check (char_length(btrim(title)) between 1 and 120),
  location text,
  introduction text not null default '',
  play_info text not null default '',
  participation_info text not null default '',
  reward_description text not null default '',
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  created_at timestamptz not null default now(),
  check (ends_at > starts_at)
);

create table if not exists public.limited_event_participants (
  event_id uuid not null references public.limited_events(id) on delete cascade,
  participant_fp text not null,
  joined_at timestamptz not null default now(),
  primary key (event_id, participant_fp)
);

alter table public.limited_events enable row level security;
alter table public.limited_event_participants enable row level security;

drop policy if exists limited_events_read_active on public.limited_events;
create policy limited_events_read_active
  on public.limited_events for select
  to anon, authenticated
  using (starts_at <= now() and ends_at > now());

revoke all on table public.limited_events from public, anon, authenticated;
revoke all on table public.limited_event_participants from public, anon, authenticated;
grant select (
  id,
  title,
  location,
  introduction,
  play_info,
  participation_info,
  reward_description,
  starts_at,
  ends_at
) on table public.limited_events to anon, authenticated;

create or replace function public.join_limited_event(
  p_event_id uuid,
  p_fp text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  inserted_count integer;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前除灵师档案。';
  end if;
  if not exists (
    select 1
    from public.archives archive
    where archive.fp = p_fp
  ) then
    raise exception '请先完成除灵师档案登记。';
  end if;
  if not exists (
    select 1
    from public.limited_events activity
    where activity.id = p_event_id
      and activity.starts_at <= now()
      and activity.ends_at > now()
  ) then
    raise exception '活动尚未开始或已结束，无法报名。';
  end if;

  insert into public.limited_event_participants (event_id, participant_fp)
  values (p_event_id, p_fp)
  on conflict (event_id, participant_fp) do nothing;
  get diagnostics inserted_count = row_count;

  if inserted_count = 0 then
    return 'already_joined';
  end if;
  return 'joined';
end;
$$;

create or replace function public.complete_bounty(
  p_bounty_id uuid,
  p_fp text,
  p_report_image text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  bounty public.bounties%rowtype;
  archive public.archives%rowtype;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前除灵师档案。';
  end if;
  if p_report_image is null or btrim(p_report_image) = '' then
    raise exception '请先上传行动报告。';
  end if;

  select *
  into bounty
  from public.bounties
  where id = p_bounty_id
  for update;

  if not found or bounty.status <> 'open' or bounty.claimed_by_fp is distinct from p_fp then
    raise exception '委托状态已变化，或当前档案不是接取人。';
  end if;

  select *
  into archive
  from public.archives
  where fp = p_fp
  order by created_at desc
  limit 1
  for update;

  if not found then
    raise exception '未找到当前除灵师档案。';
  end if;

  update public.archives
  set contribution = coalesce(archive.contribution, 0) + coalesce(bounty.reward, 0),
      money = coalesce(archive.money, 0) + coalesce(bounty.money_reward, 0)
  where id = archive.id;

  update public.bounties
  set status = 'done',
      taker_fp = p_fp,
      report_image = p_report_image
  where id = p_bounty_id;

  return jsonb_build_object(
    'contribution_reward', coalesce(bounty.reward, 0),
    'money_reward', coalesce(bounty.money_reward, 0)
  );
end;
$$;

revoke all on function public.join_limited_event(uuid, text) from public, anon, authenticated;
grant execute on function public.join_limited_event(uuid, text) to anon, authenticated;
revoke all on function public.complete_bounty(uuid, text, text) from public, anon, authenticated;
grant execute on function public.complete_bounty(uuid, text, text) to anon, authenticated;

notify pgrst, 'reload schema';
