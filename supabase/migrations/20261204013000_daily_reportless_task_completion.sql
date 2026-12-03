alter table public.tasks
  add column if not exists min_grade text,
  add column if not exists stat_requirements jsonb not null default '{}'::jsonb;

create table if not exists public.player_daily_reportless_submissions (
  participant_fp text primary key,
  used_on date not null,
  task_code text not null,
  updated_at timestamptz not null default now()
);

alter table public.player_daily_reportless_submissions enable row level security;
revoke all on table public.player_daily_reportless_submissions from public, anon, authenticated;

drop function if exists public.complete_task(text, text, text);

create or replace function public.complete_task(
  p_code text,
  p_fp text,
  p_report_image text,
  p_skip_report boolean default false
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
  task_grade text;
  is_internal boolean;
  use_daily_skip boolean := coalesce(p_skip_report, false);
  san_cost integer;
  stamina_cost integer;
  perception_gain integer;
  hp_cost integer;
  new_san integer;
  today date := pg_catalog.timezone('Asia/Shanghai', pg_catalog.now())::date;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前除灵师档案。';
  end if;

  if use_daily_skip then
    if nullif(btrim(coalesce(p_report_image, '')), '') is not null then
      raise exception '免报告提交不能包含报告图片。';
    end if;
  elsif p_report_image is null or btrim(p_report_image) = '' then
    raise exception '请上传行动报告后再提交。';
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

  if use_daily_skip then
    insert into public.player_daily_reportless_submissions as daily (
      participant_fp, used_on, task_code
    )
    values (p_fp, today, p_code)
    on conflict (participant_fp) do update
      set used_on = excluded.used_on,
          task_code = excluded.task_code,
          updated_at = pg_catalog.now()
      where daily.used_on < excluded.used_on;

    if not found then
      raise exception '今日免报告提交机会已使用。';
    end if;
  end if;

  task_grade := nullif(to_jsonb(task_row)->>'min_grade', '');
  if task_grade is null then
    task_grade := case
      when p_code ~ '^(Basics|Beginner|Assault)' then '初级'
      when p_code ~ '^(Intermediate|Medium|Routine)' then '中级'
      when p_code ~ '^Advanced' then '高级'
      when p_code ~ '^(Special|Elite)' then '特级'
      when p_code ~ '^(Intel|Tech|Supply|Admin)' then '内勤'
      else '不限'
    end;
  end if;

  is_internal := p_code ~ '^(Intel|Tech|Supply|Admin)' or task_grade = '内勤';
  if is_internal then
    base_cost := 5;
    grade_level := 0;
  elsif task_grade = '初级' or task_grade = '不限' then
    base_cost := 5;
    grade_level := 1;
  elsif task_grade = '中级' then
    base_cost := 15;
    grade_level := 2;
  elsif task_grade = '高级' then
    base_cost := 30;
    grade_level := 3;
  elsif task_grade = '特级' then
    base_cost := 50;
    grade_level := 4;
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
      report_image = case when use_daily_skip then '' else coalesce(p_report_image, '') end,
      completed_at = pg_catalog.now()
  where task_code = p_code
    and participant_fp = p_fp;

  return jsonb_build_object(
    'san_cost', san_cost,
    'stamina_cost', stamina_cost,
    'hp_cost', hp_cost,
    'perception_gain', perception_gain,
    'contribution_gain', base_cost * 5,
    'report_skip_used', use_daily_skip,
    'san', new_san
  );
end;
$$;

create or replace function public.get_daily_task_skip_status(p_fp text)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select p_fp is not null
    and exists (
      select 1
      from public.archives archive
      where archive.fp = p_fp
    )
    and not exists (
      select 1
      from public.player_daily_reportless_submissions submission
      where submission.participant_fp = p_fp
        and submission.used_on >= pg_catalog.timezone('Asia/Shanghai', pg_catalog.now())::date
    );
$$;

revoke all on function public.complete_task(text, text, text, boolean) from public, anon, authenticated;
grant execute on function public.complete_task(text, text, text, boolean) to anon, authenticated;
revoke all on function public.get_daily_task_skip_status(text) from public, anon, authenticated;
grant execute on function public.get_daily_task_skip_status(text) to anon, authenticated;

notify pgrst, 'reload schema';
