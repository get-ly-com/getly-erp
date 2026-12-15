-- 6280: Training and development: competency framework, certification management, and course tags for
-- skills-to-training suggestions. Gap, expiry and suggestion rules are worked out by hr-service
-- (competency-certs-calc.js), not here.
--
-- Reuses what already exists:
--   learning.courses       (066) the training catalogue. Courses are tagged with competencies here (hr.course_competencies).
--   learning.certificates  (066) certificates from finished in-app courses. A certification type linked to a course
--                          (hr.cert_types.course_id) counts those certificates as proof, read-only.
-- The 818 training matrix (learning.requirements / learning.external_records) stays as it is. It has no catalogue of
-- certification types with a renewal lead window, and its tables are written only through its own functions.
-- hr.role_profiles (844) keeps free-text competencies inside its own JSON; it is not readable by the service directly,
-- so required levels for gap reports live in hr.competency_role_levels.
--
-- New tables:
--   hr.competencies             the competency catalogue (levels 1-5)
--   hr.competency_role_levels   required level per job title
--   hr.competency_assessments   assessed levels per employee (history; the newest wins)
--   hr.course_competencies      which competencies a learning course builds, and to which level
--   hr.cert_types               certification types: validity, renewal lead days, mandatory job titles
--   hr.employee_certs           certificates held by employees, with an optional evidence link
-- Tenant-scoped, with RLS through public.tenant_members. Owners and admins write; every member role reads.
-- Additive only.
-- Undo: drop trigger ... on each table below; drop function hr.cc_same_tenant_guard();
--       drop table hr.employee_certs, hr.cert_types, hr.course_competencies, hr.competency_assessments,
--                  hr.competency_role_levels, hr.competencies;

create table if not exists hr.competencies (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 120),
  category text check (char_length(category) <= 80),
  description text check (char_length(description) <= 2000),
  -- What each level 1-5 means for this competency, e.g. {"1": "Aware", "5": "Expert"}
  level_descriptions jsonb not null default '{}'::jsonb check (jsonb_typeof(level_descriptions) = 'object'),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id)
);

create unique index if not exists competencies_tenant_name_idx on hr.competencies (tenant_id, lower(btrim(name)));

create table if not exists hr.competency_role_levels (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  job_title text not null check (char_length(btrim(job_title)) between 1 and 120),
  competency_id uuid not null,
  required_level integer not null check (required_level between 1 and 5),
  is_critical boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (tenant_id, competency_id) references hr.competencies (tenant_id, id) on delete cascade
);

create unique index if not exists competency_role_levels_unique_idx
  on hr.competency_role_levels (tenant_id, lower(btrim(job_title)), competency_id);
create index if not exists competency_role_levels_competency_idx on hr.competency_role_levels (competency_id);

create table if not exists hr.competency_assessments (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  competency_id uuid not null,
  level integer not null check (level between 1 and 5),
  assessed_on date not null default current_date,
  method text not null default 'manager' check (method in ('self', 'manager', 'test', 'certification', 'other')),
  assessor_employee_id uuid references hr.employees(id) on delete set null,
  note text check (char_length(note) <= 1000),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (tenant_id, competency_id) references hr.competencies (tenant_id, id) on delete cascade
);

create index if not exists competency_assessments_employee_idx on hr.competency_assessments (employee_id, competency_id, assessed_on desc);
create index if not exists competency_assessments_tenant_idx on hr.competency_assessments (tenant_id);
create index if not exists competency_assessments_competency_idx on hr.competency_assessments (competency_id);
create index if not exists competency_assessments_assessor_idx on hr.competency_assessments (assessor_employee_id);

create table if not exists hr.course_competencies (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  course_id uuid not null references learning.courses(id) on delete cascade,
  competency_id uuid not null,
  -- The level a person reaches after finishing the course
  target_level integer not null check (target_level between 1 and 5),
  created_at timestamptz not null default now(),
  primary key (course_id, competency_id),
  foreign key (tenant_id, competency_id) references hr.competencies (tenant_id, id) on delete cascade
);

create index if not exists course_competencies_tenant_idx on hr.course_competencies (tenant_id);
create index if not exists course_competencies_competency_idx on hr.course_competencies (competency_id);

create table if not exists hr.cert_types (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 1 and 160),
  issuer text check (char_length(issuer) <= 160),
  -- Null means the certificate never expires
  validity_months integer check (validity_months between 1 and 240),
  renewal_lead_days integer not null default 30 check (renewal_lead_days between 0 and 365),
  mandatory_job_titles text[] not null default '{}' check (cardinality(mandatory_job_titles) <= 100),
  -- Optional: a finished in-app course (learning.certificates) also counts as this certification
  course_id uuid references learning.courses(id) on delete set null,
  description text check (char_length(description) <= 2000),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (tenant_id, id)
);

create unique index if not exists cert_types_tenant_name_idx on hr.cert_types (tenant_id, lower(btrim(name)));
create index if not exists cert_types_course_idx on hr.cert_types (course_id);
create index if not exists cert_types_job_titles_idx on hr.cert_types using gin (mandatory_job_titles);

create table if not exists hr.employee_certs (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  employee_id uuid not null references hr.employees(id) on delete cascade,
  cert_type_id uuid not null,
  certificate_number text check (char_length(certificate_number) <= 120),
  issued_on date not null,
  -- Null means: issue date plus the type's validity months (worked out by hr-service), or never
  expires_on date,
  evidence_url text check (evidence_url is null or (char_length(evidence_url) <= 1000 and evidence_url ~* '^https?://')),
  notes text check (char_length(notes) <= 1000),
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_on is null or expires_on >= issued_on),
  foreign key (tenant_id, cert_type_id) references hr.cert_types (tenant_id, id) on delete cascade
);

create index if not exists employee_certs_tenant_idx on hr.employee_certs (tenant_id, expires_on);
create index if not exists employee_certs_employee_idx on hr.employee_certs (employee_id, cert_type_id);
create index if not exists employee_certs_type_idx on hr.employee_certs (cert_type_id);

-- Employees, assessors and courses must belong to the row's tenant (own tables use composite foreign keys)
create or replace function hr.cc_same_tenant_guard()
returns trigger
language plpgsql
set search_path to ''
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_id uuid;
begin
  v_id := nullif(v_row->>'employee_id', '')::uuid;
  if v_id is not null and not exists (select 1 from hr.employees where id = v_id and tenant_id = new.tenant_id) then
    raise exception 'Choose a person from your company' using errcode = 'P0001';
  end if;
  v_id := nullif(v_row->>'assessor_employee_id', '')::uuid;
  if v_id is not null and not exists (select 1 from hr.employees where id = v_id and tenant_id = new.tenant_id) then
    raise exception 'Choose an assessor from your company' using errcode = 'P0001';
  end if;
  v_id := nullif(v_row->>'course_id', '')::uuid;
  if v_id is not null and not exists (select 1 from learning.courses where id = v_id and tenant_id = new.tenant_id) then
    raise exception 'Choose a course from your company' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

drop trigger if exists cc_same_tenant on hr.competency_assessments;
create trigger cc_same_tenant before insert or update on hr.competency_assessments
  for each row execute function hr.cc_same_tenant_guard();
drop trigger if exists cc_same_tenant on hr.course_competencies;
create trigger cc_same_tenant before insert or update on hr.course_competencies
  for each row execute function hr.cc_same_tenant_guard();
drop trigger if exists cc_same_tenant on hr.cert_types;
create trigger cc_same_tenant before insert or update on hr.cert_types
  for each row execute function hr.cc_same_tenant_guard();
drop trigger if exists cc_same_tenant on hr.employee_certs;
create trigger cc_same_tenant before insert or update on hr.employee_certs
  for each row execute function hr.cc_same_tenant_guard();

alter table hr.competencies enable row level security;
alter table hr.competency_role_levels enable row level security;
alter table hr.competency_assessments enable row level security;
alter table hr.course_competencies enable row level security;
alter table hr.cert_types enable row level security;
alter table hr.employee_certs enable row level security;

-- Every member role reads, owners and admins write
drop policy if exists competencies_read on hr.competencies;
create policy competencies_read on hr.competencies
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists competencies_write on hr.competencies;
create policy competencies_write on hr.competencies
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists competency_role_levels_read on hr.competency_role_levels;
create policy competency_role_levels_read on hr.competency_role_levels
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists competency_role_levels_write on hr.competency_role_levels;
create policy competency_role_levels_write on hr.competency_role_levels
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists competency_assessments_read on hr.competency_assessments;
create policy competency_assessments_read on hr.competency_assessments
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists competency_assessments_write on hr.competency_assessments;
create policy competency_assessments_write on hr.competency_assessments
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists course_competencies_read on hr.course_competencies;
create policy course_competencies_read on hr.course_competencies
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists course_competencies_write on hr.course_competencies;
create policy course_competencies_write on hr.course_competencies
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists cert_types_read on hr.cert_types;
create policy cert_types_read on hr.cert_types
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists cert_types_write on hr.cert_types;
create policy cert_types_write on hr.cert_types
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

drop policy if exists employee_certs_read on hr.employee_certs;
create policy employee_certs_read on hr.employee_certs
  for select to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin', 'accountant', 'viewer')));

drop policy if exists employee_certs_write on hr.employee_certs;
create policy employee_certs_write on hr.employee_certs
  for all to authenticated
  using (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')))
  with check (tenant_id in (select tenant_id from public.tenant_members where user_id = auth.uid() and role in ('owner', 'admin')));

revoke all on hr.competencies, hr.competency_role_levels, hr.competency_assessments, hr.course_competencies,
  hr.cert_types, hr.employee_certs from public, anon;
grant select, insert, update, delete on hr.competencies, hr.competency_role_levels, hr.competency_assessments,
  hr.course_competencies, hr.cert_types, hr.employee_certs to authenticated;

revoke all on function hr.cc_same_tenant_guard() from public, anon;

notify pgrst, 'reload schema';
