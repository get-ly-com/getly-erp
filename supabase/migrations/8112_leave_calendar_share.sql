-- 8112 Leave calendar sharing.
--
-- Builds a standard calendar file (.ics) of approved leave so it can be opened in Outlook, Google Calendar or Apple
-- Calendar and shared with a team. Only people the caller may already see are included (hr.can_see_employee), and the
-- reason for leave is never included, only the name and leave type. No public link, no anon access: the signed-in
-- user downloads the file and shares it themselves.
--
-- Reused, not rebuilt: hr.leave_requests, hr.leave_types, hr.can_see_employee, hr.person_name, hr.is_member.

create or replace function hr.lv8112_ics_text(p text)
returns text language sql immutable set search_path to '' as $$
  select replace(replace(replace(replace(coalesce(p, ''), '\', '\\'), ';', '\;'), ',', '\,'), E'\n', ' ');
$$;

create or replace function hr.lv8112_leave_ics(p_tenant uuid, p_from date, p_to date)
returns text language plpgsql stable security definer set search_path to '' as $$
declare
  c_crlf constant text := E'\r\n';
  v_body text;
begin
  if not hr.is_member(p_tenant) then
    raise exception 'You are not a member of this company' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 400 then
    raise exception 'Pick a date range of up to one year';
  end if;
  select string_agg(
           'BEGIN:VEVENT' || c_crlf ||
           'UID:' || r.id || '@erpjoy-leave' || c_crlf ||
           'DTSTAMP:' || to_char(now() at time zone 'UTC', 'YYYYMMDD"T"HH24MISS"Z"') || c_crlf ||
           'DTSTART;VALUE=DATE:' || to_char(r.start_date, 'YYYYMMDD') || c_crlf ||
           'DTEND;VALUE=DATE:' || to_char(r.end_date + 1, 'YYYYMMDD') || c_crlf ||
           'SUMMARY:' || hr.lv8112_ics_text(hr.person_name(r.employee_id) || ' - ' || t.name
                                           || case when r.half_day then ' (half day)' else '' end) || c_crlf ||
           'TRANSP:TRANSPARENT' || c_crlf ||
           'END:VEVENT', c_crlf order by r.start_date)
    into v_body
    from hr.leave_requests r join hr.leave_types t on t.id = r.leave_type_id
   where r.tenant_id = p_tenant and r.status = 'approved' and r.start_date <= p_to and r.end_date >= p_from
     and hr.can_see_employee(p_tenant, r.employee_id);
  return 'BEGIN:VCALENDAR' || c_crlf || 'VERSION:2.0' || c_crlf || 'PRODID:-//ErpJoy//Leave//EN' || c_crlf ||
         'CALSCALE:GREGORIAN' || c_crlf || 'X-WR-CALNAME:Team leave' || c_crlf ||
         coalesce(v_body || c_crlf, '') || 'END:VCALENDAR' || c_crlf;
end $$;

revoke all on function hr.lv8112_ics_text(text) from public, anon;
revoke all on function hr.lv8112_leave_ics(uuid, date, date) from public, anon;
grant execute on function hr.lv8112_leave_ics(uuid, date, date) to authenticated;
