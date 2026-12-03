alter table public.archives
  add column if not exists profile_image text;

notify pgrst, 'reload schema';
