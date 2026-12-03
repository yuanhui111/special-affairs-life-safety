create table if not exists public.weapon_proposals (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  weapon_name text not null check (char_length(btrim(weapon_name)) between 1 and 100),
  description text not null check (char_length(btrim(description)) between 1 and 3000),
  requested_funds integer not null check (requested_funds > 0),
  contribution_cost integer not null check (contribution_cost >= 0),
  created_by_fp text not null,
  created_by_name text not null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at timestamptz not null default now(),
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz
);

create table if not exists public.department_fund_ledger (
  id uuid primary key default pg_catalog.gen_random_uuid(),
  department text not null check (department = '技术研发院'),
  amount integer not null check (amount > 0),
  proposal_id uuid not null unique references public.weapon_proposals(id),
  created_by uuid not null references auth.users(id),
  created_at timestamptz not null default now()
);

create table if not exists public.weapon_proposal_reviewers (
  email text primary key check (email = lower(btrim(email)) and email <> ''),
  reviewer_role text not null check (reviewer_role in ('department_admin', 'inspector')),
  created_at timestamptz not null default now()
);

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'creator_fp'
  ) and not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'created_by_fp'
  ) then
    alter table public.weapon_proposals rename column creator_fp to created_by_fp;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'design_desc'
  ) and not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'description'
  ) then
    alter table public.weapon_proposals rename column design_desc to description;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'requested_fund'
  ) and not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'requested_funds'
  ) then
    alter table public.weapon_proposals rename column requested_fund to requested_funds;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'requested_contrib'
  ) and not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposals' and column_name = 'contribution_cost'
  ) then
    alter table public.weapon_proposals rename column requested_contrib to contribution_cost;
  end if;
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposal_reviewers' and column_name = 'role'
  ) and not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'weapon_proposal_reviewers' and column_name = 'reviewer_role'
  ) then
    alter table public.weapon_proposal_reviewers rename column role to reviewer_role;
  end if;
end;
$$;

alter table public.weapon_proposals
  add column if not exists created_by_fp text,
  add column if not exists created_by_name text,
  add column if not exists reviewed_by uuid references auth.users(id),
  add column if not exists reviewed_at timestamptz;

update public.weapon_proposals proposal
set created_by_name = coalesce(archive.name, '未知提交者')
from public.archives archive
where proposal.created_by_fp = archive.fp
  and proposal.created_by_name is null;

update public.weapon_proposals
set created_by_name = '未知提交者'
where created_by_name is null;

alter table public.weapon_proposals
  alter column created_by_fp set not null,
  alter column created_by_name set not null;

alter table public.weapon_proposals enable row level security;
alter table public.department_fund_ledger enable row level security;
alter table public.weapon_proposal_reviewers enable row level security;

drop policy if exists weapon_proposals_read_shared on public.weapon_proposals;
create policy weapon_proposals_read_shared
  on public.weapon_proposals for select
  to anon, authenticated
  using (true);

drop policy if exists department_fund_ledger_read_shared on public.department_fund_ledger;
create policy department_fund_ledger_read_shared
  on public.department_fund_ledger for select
  to anon, authenticated
  using (true);

revoke all on table public.weapon_proposals from public, anon, authenticated;
revoke all on table public.department_fund_ledger from public, anon, authenticated;
revoke all on table public.weapon_proposal_reviewers from public, anon, authenticated;
revoke select on table public.weapon_proposals from anon, authenticated;
grant select (
  id,
  weapon_name,
  description,
  requested_funds,
  contribution_cost,
  status,
  created_by_name,
  created_at,
  reviewed_at
) on table public.weapon_proposals to anon, authenticated;
grant select (department, amount) on table public.department_fund_ledger to anon, authenticated;

create or replace function public.is_weapon_proposal_reviewer()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.weapon_proposal_reviewers reviewer
    where reviewer.email = lower(coalesce(auth.jwt() ->> 'email', ''))
      and reviewer.reviewer_role in ('department_admin', 'inspector')
  );
$$;

create or replace function public.submit_weapon_proposal(
  p_fp text,
  p_weapon_name text,
  p_description text,
  p_requested_funds integer,
  p_contribution_cost integer
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  archive_name text;
  proposal_id uuid;
begin
  if p_fp is null or btrim(p_fp) = '' then
    raise exception '无法确认当前档案。';
  end if;
  if p_weapon_name is null or char_length(btrim(p_weapon_name)) not between 1 and 100 then
    raise exception '武器名称需填写且不超过 100 个字符。';
  end if;
  if p_description is null or char_length(btrim(p_description)) not between 1 and 3000 then
    raise exception '设计说明需填写且不超过 3000 个字符。';
  end if;
  if p_requested_funds is null or p_requested_funds < 1 then
    raise exception '申请资金必须为大于 0 的整数。';
  end if;
  if p_contribution_cost is null or p_contribution_cost < 0 then
    raise exception '申领贡献点必须为不小于 0 的整数。';
  end if;

  select archive.name
  into archive_name
  from public.archives archive
  where archive.fp = p_fp
    and archive.district = '技术研发院'
  order by archive.created_at desc
  limit 1;

  if archive_name is null then
    raise exception '仅技术研发院档案可以提交武器提案。';
  end if;

  insert into public.weapon_proposals (
    weapon_name,
    description,
    requested_funds,
    contribution_cost,
    created_by_fp,
    created_by_name
  )
  values (
    btrim(p_weapon_name),
    btrim(p_description),
    p_requested_funds,
    p_contribution_cost,
    p_fp,
    archive_name
  )
  returning id into proposal_id;

  return proposal_id;
end;
$$;

create or replace function public.review_weapon_proposal(
  p_proposal_id uuid,
  p_decision text
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  proposal public.weapon_proposals%rowtype;
  reviewer_id uuid;
begin
  reviewer_id := auth.uid();
  if reviewer_id is null or not public.is_weapon_proposal_reviewer() then
    raise exception '当前账号没有武器提案审核权限。';
  end if;
  if p_decision not in ('approved', 'rejected') then
    raise exception '无效的审核结果。';
  end if;

  select *
  into proposal
  from public.weapon_proposals
  where id = p_proposal_id
  for update;

  if not found then
    raise exception '提案不存在。';
  end if;
  if proposal.status <> 'pending' then
    raise exception '该提案已审核，不能重复处理。';
  end if;
  if p_decision = 'approved' then
    perform pg_catalog.pg_advisory_xact_lock(
      pg_catalog.hashtextextended(lower(btrim(proposal.weapon_name)), 0)
    );
    if exists (
      select 1
      from public.weapon_proposals existing
      where existing.status = 'approved'
        and lower(btrim(existing.weapon_name)) = lower(btrim(proposal.weapon_name))
    ) then
      raise exception '已有同名武器通过审核。';
    end if;
  end if;

  update public.weapon_proposals
  set status = p_decision,
      reviewed_by = reviewer_id,
      reviewed_at = now()
  where id = p_proposal_id;

  if p_decision = 'approved' then
    insert into public.department_fund_ledger (
      department,
      amount,
      proposal_id,
      created_by
    )
    values (
      '技术研发院',
      proposal.requested_funds,
      proposal.id,
      reviewer_id
    );
  end if;

  return true;
end;
$$;

drop function if exists public.review_weapon_proposal(uuid, text, text);

revoke all on function public.is_weapon_proposal_reviewer() from public, anon, authenticated;
revoke all on function public.submit_weapon_proposal(text, text, text, integer, integer) from public, anon, authenticated;
revoke all on function public.review_weapon_proposal(uuid, text) from public, anon, authenticated;
grant execute on function public.is_weapon_proposal_reviewer() to authenticated;
grant execute on function public.submit_weapon_proposal(text, text, text, integer, integer) to anon, authenticated;
grant execute on function public.review_weapon_proposal(uuid, text) to authenticated;

-- Existing local site login is not a server-verifiable identity. The submit
-- function confirms that the supplied fingerprint belongs to a research
-- institute archive, but cannot prove who controls that browser.
-- After running this migration, add the reviewer email used for Supabase Auth.
-- Replace the email and choose department_admin or inspector:
-- insert into public.weapon_proposal_reviewers (email, reviewer_role)
-- values (lower('YOUR_REVIEWER_EMAIL'), 'inspector');

notify pgrst, 'reload schema';
