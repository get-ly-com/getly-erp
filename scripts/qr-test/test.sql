create schema t;
create table t.r (n serial, what text, ok boolean);
create function t.co() returns uuid language sql immutable as $$ select '00000000-0000-0000-0000-0000000000c1'::uuid $$;
create function t.id(a text) returns uuid language sql immutable as $$ select md5(a)::uuid $$;
create function t.as_user(a text) returns void language sql as $$ select set_config('t.uid', t.id(a)::text, false) $$;
create function t.ok(w text, b boolean) returns void language sql as $$ insert into t.r (what, ok) values (w, coalesce(b, false)) $$;
create function t.err(w text, q text, like_ text) returns void language plpgsql as $$ begin
  begin execute q; perform t.ok(w || ' (no error)', false); return; exception when others then perform t.ok(w || ' -> ' || sqlerrm, sqlerrm ilike '%' || like_ || '%'); end; end $$;
create function t.key() returns text language sql as $$ select repeat('ab', 32) $$;
create function t.fresh_token() returns text language plpgsql as $$ begin
  update hr.qr_scans set at = at - interval '1 hour';
  update hr.attendance set check_in = check_in - interval '2 minutes' where check_out is null;
  update hr.qr_devices set geofence = false, allowed_ips = '{}', is_active = true;
  return public.qr_display(t.key(), repeat('1', 32)) ->> 'token'; end $$;
insert into public.tenants values (t.co(), 'Test Co'), (t.id('co2'), 'Other Co');
insert into auth.users select t.id(x) from unnest(array['own','ann','bob','mgr','out']) x;
insert into public.tenant_members values (t.co(), t.id('own'), 'owner'), (t.co(), t.id('ann'), 'viewer'), (t.co(), t.id('bob'), 'viewer'), (t.co(), t.id('mgr'), 'accountant'), (t.co(), t.id('nolink'), 'viewer'), (t.id('co2'), t.id('out'), 'owner'), (t.id('co2'), t.id('ann'), 'viewer');
insert into hr.employees (id, tenant_id, employee_number, first_name, user_id, manager_id, start_date) values
  (t.id('e-mgr'), t.co(), 1, 'Mo', t.id('mgr'), null, '2020-01-01'), (t.id('e-ann'), t.co(), 2, 'Ann', t.id('ann'), t.id('e-mgr'), '2020-01-01'), (t.id('e-bob'), t.co(), 3, 'Bob', t.id('bob'), null, '2020-01-01'),
  (t.id('e-ann2'), t.id('co2'), 1, 'Ann', t.id('ann'), null, '2020-01-01');

-- Screens: who may set them up, and what is accepted
select t.as_user('ann');
select t.err('staff cannot add a screen', $$select hr.qr_device_save(t.co(), null, '{"name":"X"}')$$, 'owners and admins');
select t.err('staff cannot read the scan log', $$select hr.qr_scan_log(t.co(), '2026-01-01', '2026-01-02')$$, 'owners and admins');
select t.as_user('out');
select t.err('another company cannot list screens', $$select hr.qr_device_list(t.co())$$, 'Not found');
select t.err('another company cannot see the board', $$select hr.qr_board(t.co())$$, 'Not found');
select t.err('another company cannot report', $$select hr.qr_report(t.co(), '2026-01-01', '2026-01-02')$$, 'Not found');
select t.err('another company cannot open a day', $$select hr.qr_day(t.co(), t.id('e-ann'), '2026-01-01')$$, 'Not found');
select t.as_user('own');
select t.err('needs a name', $$select hr.qr_device_save(t.co(), null, '{"name":" "}')$$, 'name');
select t.err('area needs a place', $$select hr.qr_device_save(t.co(), null, '{"name":"A","geofence":true}')$$, 'where the screen is');
select t.err('bad network', $$select hr.qr_device_save(t.co(), null, '{"name":"A","allowed_ips":["office"]}')$$, 'network address');
select t.err('whole internet refused', $$select hr.qr_device_save(t.co(), null, '{"name":"A","allowed_ips":["0.0.0.0/0"]}')$$, 'too much');
select t.err('half a location', $$select hr.qr_device_save(t.co(), null, '{"name":"A","lat":"10"}')$$, 'latitude');
select t.err('QR only needs a screen', $$select hr.qr_rules_save(t.co(), '{"qr_only":true}')$$, 'Add a screen first');
select hr.qr_device_save(t.co(), null, '{"name":"Front door","lat":"51.5007","lng":"-0.1246","allowed_ips":["203.0.113.9/24"]}');
select t.ok('network is tidied', (select allowed_ips = '{203.0.113.0/24}' from hr.qr_devices));
select t.err('same name twice', $$select hr.qr_device_save(t.co(), null, '{"name":"front DOOR"}')$$, 'already');

-- The link and the screen
create table t.k as select hr.qr_device_link(t.co(), (select id from hr.qr_devices)) ->> 'key' as key;
select t.ok('only a hash of the link is kept', (select key_hash <> key and length(key) = 64 from hr.qr_devices, t.k));
select t.ok('first browser becomes the screen', (select public.qr_display(key, repeat('a', 32)) ->> 'state' = 'on' from t.k));
select t.ok('a second browser is refused', (select public.qr_display(key, repeat('b', 32)) = '{"state":"taken"}' from t.k));
select t.ok('same code while it lasts', (select public.qr_display(key, repeat('a', 32)) ->> 'token' = public.qr_display(key, repeat('a', 32)) ->> 'token' from t.k));
select t.ok('wrong link shows nothing', public.qr_display(repeat('0', 64), repeat('a', 32)) = '{"state":"gone"}' and public.qr_display(null, null) = '{"state":"gone"}');
select hr.qr_device_link(t.co(), (select id from hr.qr_devices));
select t.ok('old link stops', (select public.qr_display(key, repeat('a', 32)) ->> 'state' = 'gone' from t.k));
select t.ok('old code stops', (select count(*) = 0 from hr.qr_tokens));
select t.ok('screen reporting in is not audited', (select count(*) = 3 from public.t_audit where tbl = 'qr_devices'));
update hr.qr_devices set key_hash = encode(extensions.digest(t.key(), 'sha256'), 'hex');

-- Scans that are refused
select t.as_user('ann'); select set_config('t.ip', '203.0.113.50', false);
select t.ok('made-up code', hr.qr_scan(t.co(), repeat('f', 32)) ->> 'reason' = 'expired');
select t.ok('not a code', hr.qr_scan(t.co(), 'https://example.com') ->> 'reason' = 'not_ours');
select t.fresh_token() \gset
update hr.qr_devices set allowed_ips = '{203.0.113.0/24}'; select set_config('t.ip', '198.51.100.1', false);
select t.ok('wrong network', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'network'); select set_config('t.ip', '', false);
select t.ok('unknown network is refused', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'network'); select set_config('t.ip', '203.0.113.50', false);
update hr.qr_devices set geofence = true, radius_m = 100;
select t.ok('no location', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'no_location');
select t.ok('rough location', hr.qr_scan(t.co(), :'fresh_token', 51.5007, -0.1246, 900) ->> 'reason' = 'rough_location');
select t.ok('no accuracy given', hr.qr_scan(t.co(), :'fresh_token', 51.5007, -0.1246) ->> 'reason' = 'rough_location');
select t.ok('too far', hr.qr_scan(t.co(), :'fresh_token', 51.5107, -0.1246, 10) ->> 'reason' = 'too_far');
select t.ok('claiming poor accuracy adds 50 m at most', hr.qr_scan(t.co(), :'fresh_token', 51.5023, -0.1246, 199) ->> 'reason' = 'too_far');
select t.ok('distance is right (1.11 km)', hr.qr_metres(51.5007, -0.1246, 51.5107, -0.1246) between 1105 and 1118);
select t.ok('signed into the wrong company', hr.qr_scan(t.id('co2'), :'fresh_token') ->> 'reason' = 'other_company');
select t.as_user('nolink');
select t.ok('no employee', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'not_linked');
select t.as_user('out');
select t.err('outsider cannot scan', format('select hr.qr_scan(t.co(), %L)', :'fresh_token'), 'Not found');
select t.ok('nothing recorded yet', (select count(*) = 0 from hr.attendance));

-- Scans that work
select t.as_user('ann');
create table t.s as select hr.qr_scan(t.co(), :'fresh_token', 51.5010, -0.1246, 20, 'Phone') as j;
select t.ok('checked in', (select j ->> 'status' = 'in' and (j ->> 'ok')::boolean from t.s));
select t.ok('saved as QR time', (select source = 'qr' and check_out is null from hr.attendance));
select t.ok('same scan sent twice changes nothing', (select hr.qr_scan(t.co(), :'fresh_token', 51.5010, -0.1246, 20) = j from t.s) and (select count(*) = 1 from hr.attendance where check_out is null));
select t.ok('log keeps distance, not place', (select distance_m between 20 and 45 and ip = '203.0.113.50' from hr.qr_scans where result = 'in'));
select t.ok('screen is told', (select count(*) = 1 from public.t_nudge where topic = 'qr-attendance:' || (select live_topic from hr.qr_devices)));
select t.ok('screen greets by first name', public.qr_display(t.key(), repeat('1', 32)) -> 'last' ->> 'name' = 'Ann');
select public.qr_display(t.key(), (select repeat('1', 32))) ->> 'token' as next \gset
select t.ok('a new code after use', :'next' <> :'fresh_token');
select t.ok('second scan too soon', hr.qr_scan(t.co(), :'next', 51.5010, -0.1246, 20) ->> 'reason' = 'too_soon');
select t.as_user('bob');
select t.ok('used code', hr.qr_scan(t.co(), :'fresh_token', 51.5010, -0.1246, 20) ->> 'reason' = 'used');
select t.as_user('ann'); select t.fresh_token() \gset
insert into hr.attendance_rules (tenant_id) values (t.co());
select t.ok('checked out', hr.qr_scan(t.co(), :'fresh_token') ->> 'status' = 'out');
select t.ok('dashboard is told', (select count(*) = 1 from public.t_nudge where topic = 'qr-attendance:' || (select live_topic from hr.attendance_rules)));
select t.fresh_token() \gset
select t.ok('second session the same day', hr.qr_scan(t.co(), :'fresh_token') ->> 'status' = 'in');
select t.fresh_token() \gset
update hr.qr_tokens set shown_until = now() - interval '8 seconds' where token = :'fresh_token';
select t.ok('just run out still works', hr.qr_scan(t.co(), :'fresh_token') ->> 'status' = 'out');
select t.fresh_token() \gset
update hr.qr_tokens set shown_until = now() - interval '12 seconds' where token = :'fresh_token';
select t.ok('run out', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'expired');
select t.fresh_token() \gset
update hr.qr_devices set is_active = false;
select t.ok('screen off', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'off' and public.qr_display(t.key(), repeat('1', 32)) ->> 'state' = 'off');
update hr.qr_devices set is_active = true;
insert into hr.qr_scans (tenant_id, user_id, result) select t.co(), t.id('bob'), 'refused' from generate_series(1, 20);
select t.as_user('bob');
select t.ok('guessing is slowed down', hr.qr_scan(t.co(), :'fresh_token') ->> 'reason' = 'slow_down');

-- QR only
select t.as_user('own'); select hr.qr_rules_save(t.co(), '{"qr_only":true,"time_zone":"Asia/Karachi","late_grace":10}');
select t.err('rules: time zone', $$select hr.qr_rules_save(t.co(), '{"time_zone":"Mars"}')$$, 'time zone');
select t.err('rules: no days', $$select hr.qr_rules_save(t.co(), '{"work_days":[]}')$$, 'working day');
select t.err('rules: rubbish', $$select hr.qr_rules_save(t.co(), '{"late_grace":"soon"}')$$, 'Check the times');
select t.err('rules: out of range', $$select hr.qr_rules_save(t.co(), '{"late_grace":999}')$$, 'too big');
select t.err('rules: null', $$select hr.qr_rules_save(t.co(), '{"late_grace":null}')$$, 'too big');
select t.ok('rules are kept', (select late_grace = 10 and qr_only from hr.attendance_rules));
select t.as_user('ann');
select t.err('staff cannot use the clock button', $$select hr.clock(t.co(), 'UTC')$$, 'QR code');
select t.err('staff cannot add their own time', $$select hr.save_attendance(t.co(), null, jsonb_build_object('employee_id', t.id('e-ann'), 'check_in', '2026-03-02T09:00Z', 'check_out', '2026-03-02T10:00Z'))$$, 'QR code');
select t.err('staff cannot delete their own time', $$select hr.delete_attendance(t.co(), (select min(id::text)::uuid from hr.attendance where employee_id = t.id('e-ann')))$$, 'QR code');
select t.ok('page knows it is QR only', (hr.qr_me(t.co()) ->> 'qr_only')::boolean);
select t.as_user('mgr');
select t.ok('their manager can add a missed scan', hr.save_attendance(t.co(), null, jsonb_build_object('employee_id', t.id('e-ann'), 'check_in', '2026-02-02T09:00Z', 'check_out', '2026-02-02T10:00Z')) ->> 'source' = 'manual');
select t.as_user('own'); select hr.qr_rules_save(t.co(), '{"qr_only":false,"late_grace":5}');
select t.as_user('bob'); select t.ok('clock button back when off', hr.clock(t.co(), 'UTC') ->> 'status' = 'in');
delete from hr.attendance;

-- Day status. Karachi is UTC+5: 09:00 there is 04:00 UTC. 2 March 2026 is a Monday.
create function t.work(e text, d date, a time, b time) returns void language sql as $$
  insert into hr.attendance (tenant_id, employee_id, work_date, check_in, check_out, source) values (t.co(), t.id(e), d, (d + a) at time zone 'Asia/Karachi', (d + b + case when b < a then interval '1 day' else interval '0' end) at time zone 'Asia/Karachi', 'qr') $$;
create function t.day(e text, d date) returns table (status text, late_min int, early_min int, variance numeric, hours numeric, plan text, sessions int) language sql as $$
  select status, late_min, early_min, variance, hours, plan, sessions from hr.qr_days(t.co(), d, d, t.id(e)) $$;
select t.as_user('own');
select t.work('e-ann', '2026-03-02', '08:58', '17:10');
select t.ok('on time; 10 min over is not extra', (select status = 'present' and late_min = 0 and variance = 0.03 and hours = 8.20 from t.day('e-ann', '2026-03-02')));
select t.work('e-ann', '2026-03-03', '09:05', '17:30');
select t.ok('inside the grace; 30 min over is extra', (select status = 'present' and late_min = 0 and variance = 0.42 from t.day('e-ann', '2026-03-03')));
select t.work('e-ann', '2026-03-04', '09:20', '16:00');
select t.ok('late and left early', (select status = 'late' and late_min = 20 and early_min = 60 and variance = -1.33 from t.day('e-ann', '2026-03-04')));
select t.work('e-ann', '2026-03-05', '09:00', '12:00');
select t.ok('half day', (select status = 'half_day' and variance = -5 from t.day('e-ann', '2026-03-05')));
select t.ok('absent', (select status = 'absent' and variance = -8 from t.day('e-ann', '2026-03-06')));
select t.ok('weekend is off, not absent', (select status = 'off' and variance = 0 from t.day('e-ann', '2026-03-07')));
select t.work('e-ann', '2026-03-08', '10:00', '12:00');
select t.ok('working a day off counts as extra', (select status = 'present' and variance = 2 and late_min = 0 from t.day('e-ann', '2026-03-08')));
insert into hr.holidays values (t.co(), '2026-03-09', 'Holiday');
select t.ok('public holiday', (select status = 'holiday' from t.day('e-ann', '2026-03-09')));
insert into hr.leave_requests values (t.co(), t.id('e-ann'), '2026-03-10', '2026-03-10', false, 'approved'), (t.co(), t.id('e-ann'), '2026-03-11', '2026-03-11', false, 'pending'), (t.co(), t.id('e-ann'), '2026-03-12', '2026-03-12', true, 'approved');
select t.ok('approved leave', (select status = 'leave' and variance = 0 from t.day('e-ann', '2026-03-10')));
select t.ok('leave not approved yet', (select status = 'absent' from t.day('e-ann', '2026-03-11')));
select t.work('e-ann', '2026-03-12', '13:00', '17:00');
select t.ok('half a day of leave', (select status = 'present' and late_min = 0 and variance = 0 from t.day('e-ann', '2026-03-12')));
select t.work('e-ann', '2026-03-13', '09:00', '12:00'); select t.work('e-ann', '2026-03-13', '13:00', '17:00');
select t.ok('two sessions', (select sessions = 2 and hours = 7 and status = 'present' and variance = -1 from t.day('e-ann', '2026-03-13')));
insert into hr.rota_shifts (tenant_id, employee_id, shift_date, start_time, end_time) values (t.co(), t.id('e-bob'), '2026-03-03', '22:00', '06:00');
select t.work('e-bob', '2026-03-03', '22:30', '06:00');
select t.ok('night shift from the rota', (select status = 'late' and late_min = 30 and early_min = 0 and variance = -0.5 and plan = 'rota' from t.day('e-bob', '2026-03-03')));
select t.ok('no shift that rota week means off', (select status = 'off' from t.day('e-bob', '2026-03-04')));
select t.ok('usual day in weeks without a rota', (select status = 'absent' from t.day('e-bob', '2026-03-10')));
insert into hr.attendance (tenant_id, employee_id, work_date, check_in) values (t.co(), t.id('e-bob'), '2026-03-11', '2026-03-11T04:00Z');
select t.ok('never checked out', (select variance is null and status = 'present' from t.day('e-bob', '2026-03-11')));

-- Shifts that touch midnight stay with the day they were planned for
insert into hr.rota_shifts (tenant_id, employee_id, shift_date, start_time, end_time, break_minutes) values
  (t.co(), t.id('e-bob'), '2026-03-17', '00:00', '08:00', 0), (t.co(), t.id('e-bob'), '2026-03-18', '22:00', '06:00', 0), (t.co(), t.id('e-bob'), '2026-03-19', '22:00', '06:00', 0),
  (t.co(), t.id('e-bob'), '2026-03-24', '22:00', '06:00', 0), (t.co(), t.id('e-bob'), '2026-03-26', '09:00', '17:00', 30), (t.co(), t.id('e-bob'), '2026-03-27', '09:00', '17:00', 30), (t.co(), t.id('e-bob'), '2026-03-28', '09:00', '17:00', 30);
select t.work('e-bob', '2026-03-16', '23:55', '08:00');
select t.ok('in at 23:55 for a midnight start', (select status = 'present' and late_min = 0 and hours = 8.08 from t.day('e-bob', '2026-03-17')) and (select status = 'off' and sessions = 0 from t.day('e-bob', '2026-03-16')));
select t.work('e-bob', '2026-03-18', '21:55', '02:00'); select t.work('e-bob', '2026-03-19', '02:30', '06:00'); select t.work('e-bob', '2026-03-19', '22:45', '06:00');
select t.ok('back from a break after midnight', (select sessions = 2 and early_min = 0 and late_min = 0 and status = 'present' from t.day('e-bob', '2026-03-18')));
select t.ok('late the next night is still late', (select sessions = 1 and late_min = 45 from t.day('e-bob', '2026-03-19')));
select t.work('e-bob', '2026-03-25', '00:10', '06:00');
select t.ok('over two hours late for a night shift', (select late_min = 130 and early_min = 0 and sessions = 1 from t.day('e-bob', '2026-03-24')) and (select status = 'off' from t.day('e-bob', '2026-03-25')));
select t.ok('each session is counted once', (select sum(sessions) = 5 from hr.qr_days(t.co(), '2026-03-16', '2026-03-25', t.id('e-bob'))));
select t.ok('the day panel shows the same sessions', jsonb_array_length(hr.qr_day(t.co(), t.id('e-bob'), '2026-03-18') -> 'sessions') = 2);
-- A break in the plan
select t.work('e-bob', '2026-03-26', '09:00', '17:00');
select t.ok('staying in for the break is not extra', (select variance = 0 and hours = 8 from t.day('e-bob', '2026-03-26')));
select t.work('e-bob', '2026-03-27', '09:00', '12:00'); select t.work('e-bob', '2026-03-27', '12:30', '17:00');
select t.ok('scanning out for the break is not charged twice', (select variance = 0 from t.day('e-bob', '2026-03-27')));

-- Who the report can be narrowed to
insert into hr.employees (id, tenant_id, employee_number, first_name, employment_type, start_date, end_date) values (t.id('e-left'), t.co(), 8, 'Lee', 'full_time', '2020-01-01', '2026-02-10'), (t.id('e-con'), t.co(), 9, 'Con', 'contractor', '2020-01-01', null);
select t.ok('people list has leavers and contractors', (select j @> '[{"name":"Lee"},{"name":"Con"}]' from hr.qr_people(t.co(), '2026-02-01', '2026-02-28') j) and not (select j @> '[{"name":"Lee"}]' from hr.qr_people(t.co(), '2026-03-01', '2026-03-31') j));
select t.as_user('bob'); select t.ok('staff only find themselves in it', (select jsonb_array_length(j) = 1 from hr.qr_people(t.co(), '2026-03-01', '2026-03-31') j));
select t.as_user('out'); select t.err('another company cannot list people', $$select hr.qr_people(t.co(), '2026-03-01', '2026-03-31')$$, 'Not found');
delete from hr.employees where id in (t.id('e-left'), t.id('e-con'));

-- Forgot to scan out yesterday: refused with the reason, not turned into a check-out
insert into hr.attendance (tenant_id, employee_id, work_date, check_in, source) values (t.co(), t.id('e-ann'), (now() - interval '17 hours')::date, now() - interval '17 hours', 'qr');
do $$ declare k text; begin k := t.fresh_token(); perform t.as_user('ann'); perform t.ok('forgotten check-out is refused', hr.qr_scan(t.co(), k) ->> 'reason' = 'forgot_out'); end $$;
select t.ok('and stays open for the manager', (select count(*) = 1 from hr.attendance where employee_id = t.id('e-ann') and check_out is null and check_in > now() - interval '18 hours'));
delete from hr.attendance where employee_id = t.id('e-ann') and check_out is null;
-- On since last night: still on the board, whatever the time is now
insert into hr.attendance (tenant_id, employee_id, work_date, check_in, source) values (t.co(), t.id('e-ann'), ((now() - interval '15 hours') at time zone 'Asia/Karachi')::date, now() - interval '15 hours', 'qr');
select t.as_user('own'); select t.ok('someone in for 15 hours is on the board', (select (j -> 'counts' ->> 'in_now')::int >= 1 and (select count(*) = 1 from jsonb_array_elements(j -> 'rows') x where x ->> 'employee_id' = t.id('e-ann')::text and (x ->> 'is_open')::boolean) from hr.qr_board(t.co()) j));
delete from hr.attendance where employee_id = t.id('e-ann') and check_out is null;

-- Reports
select t.ok('report adds up', (select (j ->> 'total')::int = 5 and (j -> 'totals' ->> 'variance')::numeric = -13.88 and (j -> 'totals' ->> 'absent')::int = 1 from hr.qr_report(t.co(), '2026-03-02', '2026-03-06', t.id('e-ann')) j));
select t.ok('status filter', (select (j ->> 'total')::int = 1 from hr.qr_report(t.co(), '2026-03-02', '2026-03-06', t.id('e-ann'), 'half_day') j));
select t.ok('pages', (select jsonb_array_length(j -> 'rows') = 2 and (j ->> 'total')::int = 5 from hr.qr_report(t.co(), '2026-03-02', '2026-03-06', t.id('e-ann'), null, 2, 2) j));
select t.err('range', $$select hr.qr_report(t.co(), '2025-01-01', '2026-01-02')$$, 'three months');
select t.ok('owner sees everyone', (select (j -> 'counts' ->> 'people')::int = 3 and jsonb_typeof(j -> 'devices') = 'array' from hr.qr_board(t.co()) j));
select t.as_user('mgr'); select t.ok('a manager sees self and team', (select (j -> 'counts' ->> 'people')::int = 2 and j -> 'devices' = 'null' from hr.qr_board(t.co()) j));
select t.as_user('bob'); select t.ok('staff see only themselves', (select jsonb_array_length(j -> 'rows') = 1 and j -> 'rows' -> 0 ->> 'name' = 'Bob' from hr.qr_board(t.co()) j)
  and (select (j ->> 'total')::int = 0 from hr.qr_report(t.co(), '2026-03-02', '2026-03-06', t.id('e-ann')) j));
select t.err('staff cannot open someone else''s day', $$select hr.qr_day(t.co(), t.id('e-ann'), '2026-03-02')$$, 'Not found');
select t.as_user('ann'); select t.ok('own day', jsonb_array_length(hr.qr_day(t.co(), t.id('e-ann'), '2026-03-13') -> 'sessions') = 2);

-- Who can call what, and the tidy-up
select t.ok('screen function is all anon gets', has_function_privilege('anon', 'public.qr_display(text,text)', 'execute') and not exists (select 1 from pg_proc where pronamespace = 'hr'::regnamespace and proname ~ '^qr_' and has_function_privilege('anon', oid, 'execute')));
insert into hr.rota_rules (tenant_id, time_zone) values ('00000000-0000-4000-8000-0000000000ff', 'Mars');
select t.ok('a bad rota time zone falls back to UTC', (hr.qr_rules('00000000-0000-4000-8000-0000000000ff')).time_zone = 'UTC');
select t.ok('helpers are private', not exists (select 1 from pg_proc where pronamespace = 'hr'::regnamespace and proname in ('qr_days','qr_rules','qr_nudge','qr_only_check','qr_purge','qr_require_admin','qr_metres') and has_function_privilege('authenticated', oid, 'execute')));
select t.ok('tables are closed', not exists (select 1 from unnest(array['hr.qr_devices','hr.qr_tokens','hr.qr_scans','hr.attendance_rules']) x where has_table_privilege('authenticated', x, 'select,insert,update,delete') or has_table_privilege('anon', x, 'select')));
update hr.qr_scans set at = now() - interval '181 days' where id = (select min(id) from hr.qr_scans); create table t.c as select count(*) n from hr.qr_scans; select hr.qr_purge();
select t.ok('old scans are cleared', (select n - 1 = (select count(*) from hr.qr_scans) from t.c));
select t.as_user('own'); create table t.a as select count(*) n from hr.attendance;

select 'FAIL ' || what from t.r where not ok order by n;
select count(*) filter (where ok) || ' of ' || count(*) || ' passed' from t.r;
