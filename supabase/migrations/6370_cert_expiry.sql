-- 6370 Training and certificate expiry.
--
-- One place that answers: whose licence, certificate or training runs out in the next 30, 60 or 90 days, whose already has,
-- and, the part nothing else does, who is booked on an upcoming job or shift that needs a skill whose certificate has
-- lapsed (or will lapse before the booking).
--
-- Reuses what is already there, no new tables and no invented columns:
--   hr.sg_licences            licences and training with an expiry date (304)
--   learning.certificates     certificates from finished courses, course title from learning.courses (066)
--   learning.external_records training done outside the app, with an expiry date (818 training matrix)
--   hr.staff_documents        professional and driving licences only (836). Passports, visas and work permits are left
--                             to the document alerts that 836 already sends.
-- A newer item with the same name for the same person replaces an older one (the newest-lasting one wins, an item with no
-- expiry never runs out), so a renewed certificate does not keep showing as expiring. Staff who have left are left out.
--
-- Bookings checked, the next 30 days:
--   field service jobs  (field.jobs, status new or scheduled, with a technician): required_skills plus the job type's skills.
--                       The technician is matched to the employee through the sign-in (technicians.user_id = employees.user_id).
--   rota shifts         (hr.rota_shifts): the shift's role text.
--   guard shifts        (hr.sg_shifts): the guard's required licences (hr.sg_licences.required). 304 blocks rostering a lapsed
--                       guard when the shift is made; this also catches a licence that lapses after the shift was booked.
-- A skill matches a certificate when one name contains the other (case ignored, at least 3 letters). A skill with no
-- certificate on file at all is never flagged: we only say something when there is a certificate that has run out.
-- Rules only, no AI. Read only except the daily bell. For HR managers and owners/admins (hr.staff_doc_admin, same as the
-- staff documents page). The daily job at 10:14 UTC tells owners and admins once per booking.

-- A skill and a certificate name belong together
create or replace function hr.ce_match(p_skill text, p_cert text)
returns boolean language sql immutable set search_path to '' as $$
  select length(btrim(coalesce(p_skill, ''))) >= 3 and length(btrim(coalesce(p_cert, ''))) >= 3
     and (strpos(lower(p_cert), lower(btrim(p_skill))) > 0 or strpos(lower(p_skill), lower(btrim(p_cert))) > 0)
$$;

-- Every current licence, certificate and training of staff still employed (expires_on null = never runs out)
create or replace function hr.ce_items(p_tenant uuid)
returns table (employee_id uuid, source text, name text, expires_on date, required boolean)
language sql stable security definer set search_path to '' as $$
  with staff as (
    select e.id from hr.employees e where e.tenant_id = p_tenant and (e.end_date is null or e.end_date >= current_date)
  ), raw as (
    select l.employee_id, 'licence'::text src,
           coalesce(nullif(btrim(l.name), ''), initcap(replace(l.kind, '_', ' '))) nm, l.expires_on exp, l.required req
      from hr.sg_licences l where l.tenant_id = p_tenant
    union all
    select c.employee_id, 'course', coalesce(nullif(btrim(co.title), ''), 'Certificate'), c.expires_on, false
      from learning.certificates c left join learning.courses co on co.id = c.course_id where c.tenant_id = p_tenant
    union all
    select r.employee_id, 'training', r.course_name, r.expires_on, false
      from learning.external_records r where r.tenant_id = p_tenant
    union all
    select d.employee_id, 'document', coalesce(nullif(btrim(d.title), ''), initcap(replace(d.doc_type, '_', ' '))), d.expires_on, false
      from hr.staff_documents d
     where d.tenant_id = p_tenant and d.doc_type in ('professional_licence', 'driving_licence') and d.status <> 'rejected'
  )
  select x.employee_id, x.src, x.nm, x.exp, bool_or(x.req) over (partition by x.employee_id, lower(btrim(x.nm)))
    from raw x join staff s on s.id = x.employee_id
   where not exists (
     select 1 from raw n
      where n.employee_id = x.employee_id and lower(btrim(n.nm)) = lower(btrim(x.nm))
        and coalesce(n.exp, 'infinity'::date) > coalesce(x.exp, 'infinity'::date))
$$;

-- Upcoming bookings that need a skill whose certificate has run out (or runs out before the booking)
create or replace function hr.ce_conflicts(p_tenant uuid, p_today date default current_date, p_days int default 30)
returns table (employee_id uuid, person text, source text, ref_id uuid, label text, on_date date, need text,
               cert text, cert_expires date, state text)
language sql stable security definer set search_path to '' as $$
  with items as (select * from hr.ce_items(p_tenant)),
  need as (
    -- field service jobs
    select e.id emp, 'job'::text src, j.id ref, left('Job #' || j.number || ' ' || j.title, 120) lbl,
           coalesce(j.scheduled_start, j.window_start)::date d, k.skill
      from field.jobs j
      join field.technicians t on t.id = j.technician_id and t.tenant_id = j.tenant_id
      join hr.employees e on e.tenant_id = j.tenant_id and e.user_id = t.user_id
      left join field.job_types jt on jt.id = j.job_type_id,
      lateral unnest(j.required_skills || coalesce(jt.skills, '{}'::text[])) k(skill)
     where j.tenant_id = p_tenant and j.status in ('new', 'scheduled') and t.user_id is not null
       and coalesce(j.scheduled_start, j.window_start)::date between p_today and p_today + p_days
    union all
    -- rota shifts
    select r.employee_id, 'rota', r.id, left('Shift ' || to_char(r.shift_date, 'FMDy DD Mon') || ' ' || r.role, 120), r.shift_date, r.role
      from hr.rota_shifts r
     where r.tenant_id = p_tenant and r.employee_id is not null and nullif(btrim(r.role), '') is not null
       and r.shift_date between p_today and p_today + p_days
  ), hit as (
    select n.*, m.nm cert, m.exp
      from need n
      join lateral (select i.name nm, i.expires_on exp from items i
                     where i.employee_id = n.emp and hr.ce_match(n.skill, i.name)
                     order by coalesce(i.expires_on, 'infinity'::date) desc limit 1) m on true
     where m.exp is not null and m.exp < n.d
    union all
    -- guard shifts: required licences already lapsed by the shift date
    select s.employee_id, 'guard', s.id, left('Guard shift ' || to_char(s.starts_at, 'FMDy DD Mon HH24:MI'), 120), s.starts_at::date,
           i.name, i.name, i.expires_on
      from hr.sg_shifts s join items i on i.employee_id = s.employee_id and i.required and i.source = 'licence'
     where s.tenant_id = p_tenant and i.expires_on is not null and i.expires_on < s.starts_at::date
       and s.starts_at::date between p_today and p_today + p_days
  )
  select distinct on (h.emp, h.src, h.ref, lower(h.cert))
         h.emp, hr.person_name(h.emp), h.src, h.ref, h.lbl, h.d, h.skill, h.cert, h.exp,
         case when h.exp < p_today then 'expired' else 'lapses_first' end
    from hit h
   order by h.emp, h.src, h.ref, lower(h.cert)
$$;

-- The whole answer for one company. No role check: callers are cert_expiry (checks) and the daily job.
create or replace function hr.ce_build(p_tenant uuid, p_today date default current_date)
returns jsonb language sql stable security definer set search_path to '' as $$
  with it as (
    select i.*, i.expires_on - p_today days_left from hr.ce_items(p_tenant) i
  ), tracked as (select count(*) n, count(distinct employee_id) people from it where expires_on is not null),
  dated as (
    select it.*, hr.person_name(it.employee_id) person,
           case when expires_on < p_today then 'expired'
                when days_left <= 30 then 'd30' when days_left <= 60 then 'd60' when days_left <= 90 then 'd90' end bucket
      from it where expires_on is not null and expires_on <= p_today + 90
  ), cf as (select * from hr.ce_conflicts(p_tenant, p_today, 30)),
  c as (
    select count(*) filter (where bucket = 'expired') expired, count(*) filter (where bucket = 'd30') d30,
           count(*) filter (where bucket = 'd60') d60, count(*) filter (where bucket = 'd90') d90 from dated
  )
  select jsonb_build_object(
    'today', p_today,
    'tracked_items', (select n from tracked), 'tracked_people', (select people from tracked),
    'counts', jsonb_build_object('expired', c.expired, 'd30', c.d30, 'd60', c.d60, 'd90', c.d90),
    'items', (select coalesce(jsonb_agg(jsonb_build_object('person', x.person, 'name', x.name, 'source', x.source,
                'expires_on', x.expires_on, 'days_left', x.days_left, 'bucket', x.bucket)
                order by x.expires_on, x.person), '[]'::jsonb)
              from (select * from dated order by expires_on, person limit 40) x),
    'conflict_count', (select count(*) from cf),
    'conflicts', (select coalesce(jsonb_agg(jsonb_build_object('person', f.person, 'source', f.source, 'label', f.label,
                'on_date', f.on_date, 'need', f.need, 'cert', f.cert, 'cert_expires', f.cert_expires, 'state', f.state)
                order by f.on_date, f.person), '[]'::jsonb)
              from (select * from cf order by on_date, person limit 20) f),
    'sentence',
      case when c.expired + c.d30 + c.d60 + c.d90 = 0 and (select count(*) from cf) = 0
           then 'No licence, certificate or training expires in the next 90 days.'
      else concat_ws(' ',
        case when c.expired > 0 then format('%s already expired.', c.expired) end,
        case when c.d90 + c.d60 + c.d30 > 0 then format('%s more expire within 90 days (%s within 30).', c.d90 + c.d60 + c.d30, c.d30) end,
        case when (select count(*) from cf) > 0
             then format('%s booking%s need%s a skill whose certificate has run out.', (select count(*) from cf),
                         case when (select count(*) from cf) = 1 then '' else 's' end, case when (select count(*) from cf) = 1 then 's' else '' end) end)
      end)
  from c
$$;

-- What the card calls
create or replace function hr.cert_expiry(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if not hr.staff_doc_admin(p_tenant) then
    raise exception 'Only HR managers, owners and admins can see certificate expiry' using errcode = '42501';
  end if;
  return hr.ce_build(p_tenant, current_date);
end $$;

-- Daily: tell owners and admins once about each booking that needs a skill whose certificate has lapsed
create or replace function hr.cert_expiry_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t uuid; r record; n int := 0; v_rows int;
begin
  for t in
    select j.tenant_id from field.jobs j
     where j.status in ('new', 'scheduled') and j.technician_id is not null
       and coalesce(j.scheduled_start, j.window_start)::date between current_date and current_date + 30 and cardinality(j.required_skills) > 0
    union select r2.tenant_id from hr.rota_shifts r2 where r2.shift_date between current_date and current_date + 30 and r2.employee_id is not null
    union select s.tenant_id from hr.sg_shifts s where s.starts_at between now() and now() + interval '31 days'
  loop
    begin
      for r in select * from hr.ce_conflicts(t, current_date, 30) loop
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t, m.user_id,
               left(r.person || ' is booked on work that needs ' || r.need, 200),
               left(r.label || ' on ' || to_char(r.on_date, 'FMDy DD Mon') || '. "' || r.cert || '" '
                    || case when r.state = 'expired' then 'expired on ' else 'runs out on ' end || to_char(r.cert_expires, 'FMDD Mon YYYY')
                    || '. Renew it or move the booking.', 2000),
               '/dashboard/hr#certs',
               'certexp:' || r.source || ':' || r.ref_id || ':' || lower(r.cert) || ':' || r.cert_expires, 'insights'
          from public.tenant_members m where m.tenant_id = t and m.role in ('owner', 'admin')
        on conflict do nothing;
        get diagnostics v_rows = row_count;
        n := n + v_rows;
      end loop;
    exception when others then
      raise warning 'cert expiry % failed: %', t, sqlerrm; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function hr.ce_match(text, text), hr.ce_items(uuid), hr.ce_conflicts(uuid, date, int), hr.ce_build(uuid, date),
  hr.cert_expiry_notify_all() from public, anon, authenticated;
revoke all on function hr.cert_expiry(uuid) from public, anon;
grant execute on function hr.cert_expiry(uuid) to authenticated;

select cron.schedule('cert-expiry-daily', '14 10 * * *', 'select hr.cert_expiry_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'cert-expiry-daily');
