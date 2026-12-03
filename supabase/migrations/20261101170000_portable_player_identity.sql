create extension if not exists pgcrypto with schema extensions;

create table if not exists public.player_identities (
  normalized_name text not null,
  fp text not null,
  access_key_hash text not null,
  created_at timestamptz not null default now(),
  primary key (normalized_name, fp)
);

alter table public.player_identities enable row level security;
revoke all on table public.player_identities from public, anon, authenticated;

create or replace function public.bind_player_identity(
  p_name text,
  p_access_key text,
  p_fp text
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_normalized_name text := pg_catalog.lower(pg_catalog.btrim(coalesce(p_name, '')));
  existing public.player_identities%rowtype;
begin
  if v_normalized_name = ''
    or pg_catalog.char_length(v_normalized_name) > 100
    or p_fp is null
    or pg_catalog.btrim(p_fp) = ''
    or p_access_key is null
    or pg_catalog.char_length(p_access_key) < 8
    or pg_catalog.char_length(p_access_key) > 128 then
    raise exception '姓名、档案或访问密钥无效；密钥需为 8–128 位。';
  end if;

  select *
  into existing
  from public.player_identities identity
  where identity.normalized_name = v_normalized_name
    and identity.fp = p_fp;

  if found then
    if extensions.crypt(p_access_key, existing.access_key_hash) <> existing.access_key_hash then
      raise exception '此档案已绑定其他访问密钥。';
    end if;
    return p_fp;
  end if;

  if exists (
    select 1
    from public.player_identities identity
    where identity.normalized_name = v_normalized_name
      and identity.fp <> p_fp
      and extensions.crypt(p_access_key, identity.access_key_hash) = identity.access_key_hash
  ) then
    raise exception '该姓名与访问密钥已绑定到另一份档案。';
  end if;

  if not exists (
    select 1
    from public.archives archive
    where archive.fp = p_fp
      and pg_catalog.lower(pg_catalog.btrim(coalesce(archive.name, ''))) = v_normalized_name
  ) then
    raise exception '当前登录档案与姓名不匹配，无法绑定。';
  end if;

  insert into public.player_identities (normalized_name, fp, access_key_hash)
  values (v_normalized_name, p_fp, extensions.crypt(p_access_key, extensions.gen_salt('bf')));

  return p_fp;
end;
$$;

create or replace function public.authenticate_player_identity(
  p_name text,
  p_access_key text
)
returns text
language sql
security definer
set search_path = ''
as $$
  select identity.fp
  from public.player_identities identity
  where identity.normalized_name = pg_catalog.lower(pg_catalog.btrim(coalesce(p_name, '')))
    and p_access_key is not null
    and pg_catalog.char_length(p_access_key) between 8 and 128
    and extensions.crypt(p_access_key, identity.access_key_hash) = identity.access_key_hash
  limit 1;
$$;

revoke all on function public.bind_player_identity(text, text, text) from public, anon, authenticated;
grant execute on function public.bind_player_identity(text, text, text) to anon, authenticated;
revoke all on function public.authenticate_player_identity(text, text) from public, anon, authenticated;
grant execute on function public.authenticate_player_identity(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
