-- 9210 Candidate updates (HR > Recruitment): emails to applicants, and a private status page where they see their stage and
-- interview, and answer an offer. No sign-in: the 256-bit code in the link is the key.
-- Emails are off until an owner or admin switches them on. They go out through docs.share_mail, like signing emails.
-- Table names matter to backups (8950): "token" and "_sends" tables are kept in a backup but never written back.
-- Undo: supabase/rollback/9210_candidate_updates_down.sql
begin;

-- ---------------------------------------------------------------- tables
create table hr.candidate_settings (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  emails_on boolean not null default false,
  tell_rejected boolean not null default false,
  updated_by uuid,
  updated_at timestamptz not null default now()
);

create table hr.candidate_tokens (
  applicant_id uuid primary key references hr.applicants(id) on delete cascade,
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  token text not null unique default docs.new_token() check (token ~ '^[0-9a-f]{64}$'),
  created_at timestamptz not null default now()
);
create index candidate_tokens_tenant on hr.candidate_tokens (tenant_id);

create table hr.candidate_sends (
  id uuid primary key default gen_random_uuid(),
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  applicant_id uuid not null references hr.applicants(id) on delete cascade,
  kind text not null check (kind in ('applied', 'screening', 'interview', 'interview_cancelled', 'offer', 'rejected')),
  ref uuid not null,                 -- the applicant, interview or offer it is about, so nothing is emailed twice
  to_key text not null,              -- fingerprint of the address without its +tag, to limit what one inbox can get
  subject text not null,
  sent boolean not null,
  note text,
  created_at timestamptz not null default now(),
  unique (applicant_id, kind, ref)
);
create index candidate_sends_tenant on hr.candidate_sends (tenant_id, created_at);
create index candidate_sends_day on hr.candidate_sends (created_at) where sent;
create index candidate_sends_to on hr.candidate_sends (to_key, created_at) where sent and kind = 'applied';

alter table hr.candidate_settings enable row level security;
alter table hr.candidate_tokens enable row level security;
alter table hr.candidate_sends enable row level security;
revoke all on hr.candidate_settings, hr.candidate_tokens, hr.candidate_sends from public, anon, authenticated;

-- ---------------------------------------------------------------- helpers
create function hr.candidate_settings_of(p_tenant uuid) returns hr.candidate_settings
language plpgsql stable security definer set search_path to '' as $$
declare s hr.candidate_settings;
begin
  select * into s from hr.candidate_settings where tenant_id = p_tenant;
  if not found then s := row(p_tenant, false, false, null, now())::hr.candidate_settings; end if;
  return s;
end $$;

-- Anyone can type any name on the public form, so a name that could carry a link or a message is left out of the email
create function hr.candidate_greeting(p_name text) returns text
language sql immutable set search_path to '' as $$
  select case when length(btrim(p_name)) between 1 and 60 and p_name !~ '[[:cntrl:]/:@<>0-9]' and p_name !~ '\.\S'
    then 'Hello ' || btrim(p_name) || ',' else 'Hello,' end;
$$;

create function hr.candidate_token(p_person hr.applicants) returns text
language plpgsql security definer set search_path to '' as $$
declare v text;
begin
  insert into hr.candidate_tokens (applicant_id, tenant_id) values (p_person.id, p_person.tenant_id) on conflict (applicant_id) do nothing;
  select token into v from hr.candidate_tokens where applicant_id = p_person.id;
  return v;
end $$;

-- Free companies get few: anyone can open one, and the mail carries ErpJoy's name
create function hr.candidate_mail_limit(p_tenant uuid) returns int
language sql stable security definer set search_path to '' as $$
  select case when sysadmin.tenant_plan(p_tenant) = 'free' then 20 else 500 end;
$$;

-- Sends one email and records it. Never stops the hiring step that caused it.
create function hr.candidate_mail(p_person hr.applicants, p_kind text, p_ref uuid, p_subject text, p_body text) returns boolean
language plpgsql security definer set search_path to '' as $$
declare
  v_ok boolean := false;
  v_why text;
  v_limit int;
  v_today int;
  v_id uuid;
  v_key text := md5(regexp_replace(lower(btrim(p_person.email)), '\+[^@]*@', '@'));
  v_subject text := left(regexp_replace(p_subject, '[[:cntrl:]]+', ' ', 'g'), 200);
begin
  if not (hr.candidate_settings_of(p_person.tenant_id)).emails_on then return false; end if;
  insert into hr.candidate_sends as s (tenant_id, applicant_id, kind, ref, to_key, subject, sent) values (p_person.tenant_id, p_person.id, p_kind, p_ref, v_key, v_subject, false)
    on conflict (applicant_id, kind, ref) do update set subject = excluded.subject, created_at = now() where not s.sent returning id into v_id;
  if v_id is null then return false; end if;   -- already told
  v_limit := hr.candidate_mail_limit(p_person.tenant_id);
  select count(*) into v_today from hr.candidate_sends where tenant_id = p_person.tenant_id and sent and created_at > now() - interval '1 day';
  -- The public form may use only half of the day's emails, so a flood of applications can't stop interview and offer emails
  if v_today >= (case when p_kind = 'applied' then v_limit / 2 else v_limit end) then
    v_why := 'Today''s limit for candidate emails was reached';
  elsif (select count(*) from hr.candidate_sends where sent and created_at > now() - interval '1 day') >= 5000 then
    v_why := 'Too many candidate emails are going out today';
  -- Anyone can type someone else's address on the public form
  elsif p_kind = 'applied' and (select count(*) from hr.candidate_sends where to_key = v_key and kind = 'applied' and sent and created_at > now() - interval '1 day') >= 3 then
    v_why := 'This address already got 3 application emails today';
  else
    v_ok := coalesce(docs.share_mail(p_person.tenant_id, p_person.email, v_subject,
      hr.candidate_greeting(p_person.full_name) || E'\n\n' || p_body || E'\n\nSee your application here:\nhttps://app.erpjoy.com/candidate/'
      || hr.candidate_token(p_person) || E'\n\nThis link is only for you. Please do not forward it. If you did not apply for this job, you can ignore this email.'), false);
    if not v_ok then v_why := 'Email is not set up for this company'; end if;
  end if;
  update hr.candidate_sends set sent = v_ok, note = v_why where id = v_id;
  perform hr.applicant_log(p_person, case when v_ok then 'Emailed the candidate: ' || v_subject else 'The candidate was not emailed about "' || v_subject || '". ' || v_why || '. Copy their link and send it yourself.' end);
  return v_ok;
exception when others then
  raise warning 'candidate_mail: %', sqlerrm;
  return false;
end $$;

create function hr.candidate_when(p_tenant uuid, p_at timestamptz) returns text
language sql stable security definer set search_path to '' as $$
  select to_char(p_at at time zone z, 'FMDay FMDD FMMonth YYYY, HH24:MI') || ' (' || replace(z, '_', ' ') || ' time)' from (select scheduler.tz(p_tenant) z) t;
$$;

-- What a candidate may see about how to join. The video "place" box was written for the team, so only a link in it is shown.
create function hr.candidate_place(p_interview hr.interviews) returns text
language sql stable security definer set search_path to '' as $$
  select case when p_interview.kind <> 'video' then p_interview.location
    else coalesce((select m.room_url from scheduler.meetings m where m.id = p_interview.meeting_id),
      case when p_interview.location ~* '^https://\S+$' then p_interview.location end) end;
$$;

-- ---------------------------------------------------------------- what sends an email
-- The five-minute checks keep old rows quiet when a backup is put back
create function hr.candidate_on_applicant() returns trigger
language plpgsql security definer set search_path to '' as $$
declare v_title text; v_company text;
begin
  select title into v_title from hr.jobs where id = new.job_id;
  select name into v_company from public.tenants where id = new.tenant_id;
  if tg_op = 'INSERT' then
    if new.source = 'careers' and new.created_at > now() - interval '5 minutes' then
      perform hr.candidate_mail(new, 'applied', new.id, 'We have your application: ' || v_title,
        'Thank you for applying for ' || v_title || ' at ' || v_company || '. Your application has arrived and the hiring team will read it.');
    end if;
  elsif new.stage_changed_at > now() - interval '5 minutes' then
    if new.stage = 'screening' and old.stage = 'applied' then
      perform hr.candidate_mail(new, 'screening', new.id, 'Your application is being reviewed: ' || v_title,
        v_company || ' is now reviewing your application for ' || v_title || '.');
    elsif new.stage = 'rejected' and (hr.candidate_settings_of(new.tenant_id)).tell_rejected then
      perform hr.candidate_mail(new, 'rejected', new.id, 'Your application for ' || v_title,
        'Thank you for your interest in ' || v_title || ' at ' || v_company || '. We have decided not to move forward with your application this time. We wish you well in your search.');
    end if;
  end if;
  return null;
exception when others then
  raise warning 'candidate_on_applicant: %', sqlerrm;
  return null;
end $$;
create trigger candidate_applied after insert on hr.applicants for each row execute function hr.candidate_on_applicant();
create trigger candidate_stage after update of stage on hr.applicants for each row
  when (old.stage is distinct from new.stage) execute function hr.candidate_on_applicant();

create function hr.candidate_on_interview() returns trigger
language plpgsql security definer set search_path to '' as $$
declare person hr.applicants; v_title text; v_company text; v_place text;
begin
  if new.starts_at < now() then return null; end if;
  select * into person from hr.applicants where id = new.applicant_id;
  select title into v_title from hr.jobs where id = person.job_id;
  select name into v_company from public.tenants where id = new.tenant_id;
  if tg_op = 'INSERT' then
    if new.status <> 'scheduled' or new.created_at < now() - interval '5 minutes' then return null; end if;
    v_place := hr.candidate_place(new);
    perform hr.candidate_mail(person, 'interview', new.id, 'Your interview for ' || v_title,
      v_company || ' would like to interview you for ' || v_title || E'.\n\nWhen: ' || hr.candidate_when(new.tenant_id, new.starts_at)
      || E'\nHow long: ' || new.duration_minutes || ' minutes'
      || E'\nHow: ' || case new.kind when 'video' then 'Video call' when 'phone' then 'Phone call' else 'In person' end
      || case when v_place is not null then E'\n' || case new.kind when 'video' then 'Join here: ' when 'phone' then 'Phone number: ' else 'Where: ' end || v_place else '' end
      || E'\n\nYou can add it to your calendar from the page below.');
  elsif new.status = 'cancelled' and old.status = 'scheduled' and person.stage <> 'hired' then
    perform hr.candidate_mail(person, 'interview_cancelled', new.id, 'Interview cancelled: ' || v_title,
      'Your interview with ' || v_company || ' on ' || hr.candidate_when(new.tenant_id, new.starts_at) || ' is cancelled. If a new time is set, we will email you.');
  end if;
  return null;
exception when others then
  raise warning 'candidate_on_interview: %', sqlerrm;
  return null;
end $$;
create trigger candidate_interview after insert or update of status on hr.interviews for each row execute function hr.candidate_on_interview();

-- The pay and the letter stay on the page: they are never in the email
create function hr.candidate_on_offer() returns trigger
language plpgsql security definer set search_path to '' as $$
declare person hr.applicants; v_title text; v_company text;
begin
  select * into person from hr.applicants where id = new.applicant_id;
  if auth.uid() is null then return null; end if;   -- a backup being put back
  if person.stage <> 'offer' then
    perform hr.applicant_log(person, 'The candidate was not emailed about the offer, because they are not at the Offer stage.');
    return null;
  end if;
  select title into v_title from hr.jobs where id = person.job_id;
  select name into v_company from public.tenants where id = new.tenant_id;
  perform hr.candidate_mail(person, 'offer', new.id, 'Your job offer from ' || v_company,
    v_company || ' would like to offer you the job of ' || v_title || '. You can read the offer letter and answer it on the page below.');
  return null;
exception when others then
  raise warning 'candidate_on_offer: %', sqlerrm;
  return null;
end $$;
create trigger candidate_offer after update of status on hr.offers for each row
  when (old.status = 'draft' and new.status = 'sent') execute function hr.candidate_on_offer();

-- A candidate's "no" stands: hiring someone at the same moment can't turn it into a yes
create function hr.candidate_keep_decline() returns trigger
language plpgsql set search_path to '' as $$
begin
  raise exception 'This offer was declined already. Reload the page.';
end $$;
create trigger candidate_keep_decline before update of status on hr.offers for each row
  when (old.status = 'declined' and new.status = 'accepted') execute function hr.candidate_keep_decline();

-- ---------------------------------------------------------------- for the hiring team
create function hr.candidate_settings_get(p_tenant uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare s hr.candidate_settings;
begin
  if not hr.is_member(p_tenant) then raise exception 'Not found'; end if;
  s := hr.candidate_settings_of(p_tenant);
  return jsonb_build_object('emails_on', s.emails_on, 'tell_rejected', s.tell_rejected, 'can_edit', hr.is_manager(p_tenant),
    'demo', coalesce(demo.is_demo_tenant(p_tenant), false), 'daily_limit', hr.candidate_mail_limit(p_tenant));
end $$;

create function hr.candidate_settings_save(p_tenant uuid, p_emails_on boolean, p_tell_rejected boolean) returns jsonb
language plpgsql security definer set search_path to '' as $$
begin
  perform hr.require_recruiter(p_tenant);
  insert into hr.candidate_settings as t (tenant_id, emails_on, tell_rejected, updated_by)
    values (p_tenant, coalesce(p_emails_on, false), coalesce(p_tell_rejected, false), auth.uid())
  on conflict (tenant_id) do update set emails_on = excluded.emails_on, tell_rejected = excluded.tell_rejected, updated_by = excluded.updated_by, updated_at = now();
  return hr.candidate_settings_get(p_tenant);
end $$;

-- The page can show an offer and accept it, so only owners and admins get the link. p_reset stops the old one.
create function hr.candidate_link(p_tenant uuid, p_applicant uuid, p_reset boolean default false) returns text
language plpgsql security definer set search_path to '' as $$
declare person hr.applicants := hr.require_applicant(p_tenant, p_applicant);
begin
  perform hr.require_recruiter(p_tenant);
  if p_reset then
    delete from hr.candidate_tokens where applicant_id = person.id;
    perform hr.applicant_log(person, 'Made a new candidate link. The old one stopped working.');
  end if;
  return hr.candidate_token(person);
end $$;

-- ---------------------------------------------------------------- for the candidate
-- Works while the application is open, and for 90 days after it is decided
create function hr.candidate_by_token(p_token text) returns hr.applicants
language plpgsql stable security definer set search_path to '' as $$
declare person hr.applicants;
begin
  if p_token ~ '^[0-9a-f]{64}$' then
    select a.* into person from hr.candidate_tokens t join hr.applicants a on a.id = t.applicant_id join public.tenants n on n.id = a.tenant_id
      where t.token = p_token and n.is_active and (a.stage not in ('hired', 'rejected') or a.stage_changed_at > now() - interval '90 days');
  end if;
  if person.id is null then raise exception 'This link does not work any more. Please contact the company.'; end if;
  return person;
end $$;

create function public.candidate_status(p_token text) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare
  person hr.applicants := hr.candidate_by_token(p_token);
  -- Someone turned down is only told so here when the company chose to tell people
  v_quiet boolean := person.stage = 'rejected' and not (hr.candidate_settings_of(person.tenant_id)).tell_rejected;
  -- Writing a draft moves them to Offer. They are not told until it is sent.
  v_early boolean := person.stage = 'offer' and not exists (select 1 from hr.offers where applicant_id = person.id and status in ('sent', 'accepted', 'declined'));
begin
  return jsonb_build_object(
    'company', (select name from public.tenants where id = person.tenant_id),
    'job', (select title from hr.jobs where id = person.job_id),
    'name', person.full_name,
    'applied_at', person.created_at,
    'stage', case when v_quiet then 'no_update' when v_early then 'interview' else person.stage end,
    'interviews', coalesce((
      select jsonb_agg(jsonb_build_object('id', i.id, 'starts_at', i.starts_at, 'minutes', i.duration_minutes, 'kind', i.kind,
          'status', i.status, 'place', hr.candidate_place(i)) order by i.starts_at)
        from hr.interviews i where i.applicant_id = person.id and i.starts_at + make_interval(mins => i.duration_minutes) > now()
          and i.status in ('scheduled', 'cancelled')), '[]'::jsonb),
    'offer', case when person.stage in ('offer', 'hired') then (
      select jsonb_build_object('id', o.id, 'status', o.status, 'letter', o.body, 'start_date', o.start_date, 'decided_at', o.decided_at)
        from hr.offers o where o.applicant_id = person.id and o.status in ('sent', 'accepted', 'declined') order by o.created_at desc limit 1) end);
end $$;

create function public.candidate_answer_offer(p_token text, p_offer uuid, p_accept boolean, p_name text) returns jsonb
language plpgsql security definer set search_path to '' as $$
declare
  person hr.applicants := hr.candidate_by_token(p_token);
  offer hr.offers;
  v_name text := btrim(regexp_replace(coalesce(p_name, ''), '[[:cntrl:]]+', ' ', 'g'));
  v_title text;
begin
  if p_accept is null then raise exception 'Choose accept or decline'; end if;
  if p_accept and length(v_name) not between 2 and 200 then raise exception 'Type your full name to accept'; end if;
  -- Holds off a stage change or a hire. 'No key' lets the team's own offer steps still write history, so the two can't deadlock.
  select * into person from hr.applicants where id = person.id for no key update;
  if person.stage <> 'offer' then raise exception 'This offer is no longer open. Please contact the company.'; end if;
  select * into offer from hr.offers where id = p_offer and applicant_id = person.id for update;
  if not found or offer.status in ('draft', 'withdrawn') then
    raise exception 'This offer is no longer open. Please contact the company.';
  end if;
  if offer.status <> 'sent' then raise exception 'You have already answered this offer'; end if;
  update hr.offers set status = case when p_accept then 'accepted' else 'declined' end, decided_at = now() where id = offer.id;
  perform hr.applicant_log(person, case when p_accept then 'Offer accepted by the candidate on their status page, signed "' || v_name || '"'
    else 'Offer declined by the candidate on their status page' end);
  select title into v_title from hr.jobs where id = person.job_id;
  perform hr.alert_recruiters(person.tenant_id, person.job_id, person.full_name || case when p_accept then ' accepted your offer' else ' declined your offer' end,
    v_title, '/dashboard/hr/recruitment/' || person.job_id || '?applicant=' || person.id, 'offer-answer:' || offer.id);
  return public.candidate_status(p_token);
end $$;

-- ---------------------------------------------------------------- who may call what
do $$
declare f record;
begin
  for f in select p.oid::regprocedure::text sig, p.proname from pg_proc p where p.pronamespace = 'hr'::regnamespace and p.proname in
    ('candidate_settings_of', 'candidate_greeting', 'candidate_token', 'candidate_mail_limit', 'candidate_mail', 'candidate_when', 'candidate_place',
     'candidate_on_applicant', 'candidate_on_interview', 'candidate_on_offer', 'candidate_keep_decline', 'candidate_settings_get', 'candidate_settings_save', 'candidate_link', 'candidate_by_token')
  loop
    execute format('revoke all on function %s from public, anon, authenticated', f.sig);
    if f.proname in ('candidate_settings_get', 'candidate_settings_save', 'candidate_link') then
      execute format('grant execute on function %s to authenticated', f.sig);
    end if;
  end loop;
end $$;
revoke all on function public.candidate_status(text), public.candidate_answer_offer(text, uuid, boolean, text) from public;
grant execute on function public.candidate_status(text), public.candidate_answer_offer(text, uuid, boolean, text) to anon, authenticated;

commit;
notify pgrst, 'reload schema';
