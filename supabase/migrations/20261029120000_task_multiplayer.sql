create table if not exists public.task_participants (
  task_code text not null,
  participant_fp text not null,
  status text not null default 'accepted' check (status in ('accepted', 'completed')),
  report_image text not null default '',
  joined_at timestamptz not null default now(),
  completed_at timestamptz,
  primary key (task_code, participant_fp)
);

alter table public.task_participants enable row level security;
revoke all on table public.task_participants from public, anon, authenticated;

insert into public.task_participants (task_code, participant_fp)
select tasks.code, btrim(taker.fp)
from public.tasks
cross join lateral unnest(string_to_array(coalesce(tasks.takers, ''), ',')) as taker(fp)
where btrim(taker.fp) <> ''
on conflict (task_code, participant_fp) do nothing;

create or replace function public.claim_task(
  p_code text,
  p_fp text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  task_row public.tasks%rowtype;
  participant_count integer;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前除灵师档案。';
  end if;
  if not exists (
    select 1 from public.archives archive where archive.fp = p_fp
  ) then
    raise exception '请先完成除灵师档案登记。';
  end if;

  select *
  into task_row
  from public.tasks
  where code = p_code
  for update;

  if not found or task_row.status = 'done' then
    raise exception '任务不存在或已结束。';
  end if;
  if exists (
    select 1
    from public.task_participants participant
    where participant.task_code = p_code
      and participant.participant_fp = p_fp
  ) then
    return 'already_joined';
  end if;

  select count(*)
  into participant_count
  from public.task_participants participant
  where participant.task_code = p_code;

  if participant_count >= 100 then
    raise exception '该任务接取人数已达上限（100人）。';
  end if;

  insert into public.task_participants (task_code, participant_fp)
  values (p_code, p_fp);

  update public.tasks
  set takers = concat_ws(',', nullif(btrim(coalesce(takers, '')), ''), p_fp)
  where code = p_code;

  return 'joined';
end;
$$;

create or replace function public.complete_task(
  p_code text,
  p_fp text,
  p_report_image text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  task_row public.tasks%rowtype;
  participant public.task_participants%rowtype;
  archive public.archives%rowtype;
  base_cost integer := 0;
  grade_level integer := 1;
  is_internal boolean;
  san_cost integer;
  stamina_cost integer;
  perception_gain integer;
  hp_cost integer;
  new_san integer;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前除灵师档案。';
  end if;

  select *
  into task_row
  from public.tasks
  where code = p_code
  for update;

  if not found or task_row.status = 'done' then
    raise exception '任务不存在或已结束。';
  end if;

  select *
  into participant
  from public.task_participants
  where task_code = p_code
    and participant_fp = p_fp
  for update;

  if not found then
    raise exception '当前档案尚未接取该任务。';
  end if;
  if participant.status = 'completed' then
    raise exception '该档案已提交并结算此任务。';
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

  is_internal := p_code ~ '^(Intel|Tech|Supply|Admin)';
  if p_code ~ '^(Basics|Beginner|Assault|Routine)' then
    base_cost := 5;
    grade_level := 1;
  elsif p_code like 'Intermediate%' then
    base_cost := 15;
    grade_level := 2;
  elsif p_code like 'Advanced%' then
    base_cost := 30;
    grade_level := 3;
  elsif is_internal then
    base_cost := 5;
    grade_level := 0;
  end if;

  san_cost := floor(base_cost * 0.8);
  stamina_cost := case when is_internal then 3 else base_cost end;
  perception_gain := case when is_internal then 0 else grade_level * 2 end;
  hp_cost := case
    when is_internal or base_cost = 0 then 0
    else floor(random() * (base_cost + 1))::integer
  end;
  new_san := greatest(0, coalesce(archive.san, 100) - san_cost);

  update public.archives
  set san = new_san,
      spirit = case when is_internal then coalesce(archive.spirit, 100)
                    else greatest(0, coalesce(archive.spirit, 100) - base_cost) end,
      stamina = greatest(0, coalesce(archive.stamina, 100) - stamina_cost),
      perception = coalesce(archive.perception, 0) + perception_gain,
      hp = greatest(0, coalesce(archive.hp, 100) - hp_cost),
      contribution = coalesce(archive.contribution, 0) + (base_cost * 5)
  where id = archive.id;

  update public.task_participants
  set status = 'completed',
      report_image = coalesce(p_report_image, ''),
      completed_at = now()
  where task_code = p_code
    and participant_fp = p_fp;

  return jsonb_build_object(
    'san_cost', san_cost,
    'stamina_cost', stamina_cost,
    'hp_cost', hp_cost,
    'perception_gain', perception_gain,
    'contribution_gain', base_cost * 5,
    'san', new_san
  );
end;
$$;

create or replace function public.get_my_task_completions(p_fp text)
returns table(task_code text)
language sql
security definer
set search_path = ''
as $$
  select participant.task_code
  from public.task_participants participant
  where participant.participant_fp = p_fp
    and participant.status = 'completed'
    and exists (
      select 1 from public.archives archive where archive.fp = p_fp
    );
$$;

create or replace function public.get_task_reports()
returns table(task_code text, report_image text, completed_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select participant.task_code, participant.report_image, participant.completed_at
  from public.task_participants participant
  where participant.status = 'completed'
    and participant.report_image <> ''
  order by participant.completed_at desc
  limit 8;
$$;

revoke all on function public.claim_task(text, text) from public, anon, authenticated;
grant execute on function public.claim_task(text, text) to anon, authenticated;
revoke all on function public.complete_task(text, text, text) from public, anon, authenticated;
grant execute on function public.complete_task(text, text, text) to anon, authenticated;
revoke all on function public.get_my_task_completions(text) from public, anon, authenticated;
grant execute on function public.get_my_task_completions(text) to anon, authenticated;
revoke all on function public.get_task_reports() from public, anon, authenticated;
grant execute on function public.get_task_reports() to anon, authenticated;

notify pgrst, 'reload schema';
