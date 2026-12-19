-- 6910 Public distributor applications with automatic vetting.
-- Anyone can apply (anon). The score uses only what they tell us. Strong applicants in a
-- country with no active distributor are auto-approved as Referral partners with that
-- country (not exclusive). Everyone else waits in 'vetting' for a platform admin.

create table if not exists distribution.apply_throttle (
  day date not null default current_date,
  ip_hash text not null,
  n int not null default 0,
  primary key (day, ip_hash)
);
alter table distribution.apply_throttle enable row level security;

create or replace function distribution.apply(p jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_country text := upper(trim(coalesce(p->>'country', '')));
  v_email text := lower(trim(coalesce(p->>'email', '')));
  v_name text := trim(coalesce(p->>'company_name', ''));
  v_staff int := least(greatest(coalesce((p->>'sales_staff')::int, 0), 0), 10000);
  v_clients int := least(greatest(coalesce((p->>'current_clients')::int, 0), 0), 1000000);
  v_trades text[] := coalesce(array(select jsonb_array_elements_text(coalesce(p->'trades','[]'::jsonb)) limit 20), '{}');
  v_score int; v_open boolean; v_id uuid; v_status text;
  v_ip text := coalesce(current_setting('request.headers', true)::jsonb->>'x-forwarded-for', 'none');
  v_ip_hash text := encode(extensions.digest(v_ip, 'sha256'), 'hex');
  v_n int;
begin
  if length(v_name) < 2 or length(v_name) > 200 then raise exception 'Please enter your company name'; end if;
  if v_email !~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'Please enter a valid email'; end if;
  if v_country !~ '^[A-Z]{2}$' then raise exception 'Please choose your country'; end if;

  insert into distribution.apply_throttle (ip_hash, n) values (v_ip_hash, 1)
  on conflict (day, ip_hash) do update set n = distribution.apply_throttle.n + 1 returning n into v_n;
  if v_n > 5 then raise exception 'Too many applications today. Please try again tomorrow.'; end if;

  if exists (select 1 from distribution.distributors where lower(email) = v_email) then
    return jsonb_build_object('status', 'already_applied');
  end if;

  v_score := least(100,
      least(v_staff, 20) * 2
    + least(v_clients / 10, 30)
    + case when coalesce(p->>'website','') ~* '^https?://' then 10 else 0 end
    + case when coalesce(p->>'erp_experience','') in ('yes','true') then 15 else 0 end
    + least(coalesce(array_length(v_trades, 1), 0) * 3, 15));

  v_open := not exists (select 1 from distribution.territories t join distribution.distributors d
    on d.id = t.distributor_id and d.status = 'active' where t.country = v_country);
  v_status := case when v_score >= 50 and v_open then 'active' else 'vetting' end;

  insert into distribution.distributors (company_name, contact_name, email, phone, website, home_country,
    trades, status, fit_score, last_activity_at, notes)
  values (v_name, left(p->>'contact_name', 200), v_email, left(p->>'phone', 50), left(p->>'website', 300), v_country,
    v_trades, v_status, v_score, now(), left(p->>'pitch', 2000))
  returning id into v_id;

  if v_status = 'active' then
    insert into distribution.territories (distributor_id, country) values (v_id, v_country);
  end if;
  insert into distribution.autopilot_log (action, subject_id, detail)
    values ('application', v_id, jsonb_build_object('country', v_country, 'score', v_score, 'status', v_status));

  return jsonb_build_object('status', case when v_status = 'active' then 'approved' else 'in_review' end);
end $$;

revoke all on function distribution.apply(jsonb) from public;
grant usage on schema distribution to anon;
grant execute on function distribution.apply(jsonb) to anon, authenticated;
