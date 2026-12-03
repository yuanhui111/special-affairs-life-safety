create or replace function public.get_task_reports()
returns table(task_code text, report_image text, completed_at timestamptz)
language sql
security definer
set search_path = ''
as $$
  select participant.task_code, participant.report_image, participant.completed_at
  from public.task_participants participant
  where participant.status = 'completed'
    and participant.report_image is not null
    and participant.report_image <> ''
  order by participant.completed_at desc
  limit 8;
$$;

revoke all on function public.get_task_reports() from public, anon, authenticated;
grant execute on function public.get_task_reports() to anon, authenticated;

notify pgrst, 'reload schema';
