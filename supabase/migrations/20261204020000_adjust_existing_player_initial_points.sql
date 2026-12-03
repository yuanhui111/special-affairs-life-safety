create table if not exists public.player_initial_points_adjustments (
  participant_fp text primary key,
  added_points integer not null,
  applied_at timestamptz not null default now()
);

alter table public.player_initial_points_adjustments enable row level security;
revoke all on table public.player_initial_points_adjustments from public, anon, authenticated;

with latest_archives as (
  select distinct on (archive.fp)
    archive.id,
    archive.fp,
    archive.grade,
    coalesce(archive.free_stat_points, 0) as free_points,
    coalesce(archive.stat_atk, 0)
      + coalesce(archive.stat_con, 0)
      + coalesce(archive.stat_will, 0)
      + coalesce(archive.stat_spr, 0)
      + coalesce(archive.stat_per, 0)
      + coalesce(archive.stat_rec, 0) as allocated_points
  from public.archives archive
  where archive.fp is not null
    and btrim(archive.fp) <> ''
    and archive.grade in ('初级', '中级', '高级', '特级')
  order by archive.fp, archive.created_at desc
),
adjustments as (
  select
    id,
    fp,
    case grade
      when '初级' then case when free_points = 0 and allocated_points = 0 then 20 else 0 end
      when '中级' then case when free_points = 0 and allocated_points = 0 then 40 else 5 end
      when '高级' then case when free_points = 0 and allocated_points = 0 then 60 else 10 end
      when '特级' then case when free_points = 0 and allocated_points = 0 then 100 else 20 end
    end as added_points
  from latest_archives
),
recorded as (
  insert into public.player_initial_points_adjustments (participant_fp, added_points)
  select fp, added_points
  from adjustments
  on conflict (participant_fp) do nothing
  returning participant_fp, added_points
)
update public.archives archive
set free_stat_points = coalesce(archive.free_stat_points, 0) + recorded.added_points
from adjustments
join recorded on recorded.participant_fp = adjustments.fp
where archive.id = adjustments.id
  and recorded.added_points > 0;

notify pgrst, 'reload schema';
