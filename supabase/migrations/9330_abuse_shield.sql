-- 9330 Abuse Shield, part 1: one daily email limit per company, name check, risk score and pause.
-- A paused company keeps all its data and keeps working. Invoices, reminders and campaigns wait in their queues until it is
-- allowed again. Contract, signing and message emails have no queue: they are refused, and the screens say so.
-- Undo: supabase/rollback/9330_abuse_shield_down.sql (undo 9340 first)
begin;
set local lock_timeout = '5s';

create table platform.shield_settings (
  id boolean primary key default true check (id),
  free_new int not null default 30 check (free_new between 1 and 100000),
  free_daily int not null default 100 check (free_daily between 1 and 100000),
  paid_new int not null default 300 check (paid_new between 1 and 100000),
  paid_daily int not null default 2000 check (paid_daily between 1 and 100000),
  new_days int not null default 14 check (new_days between 0 and 365),
  pause_score int not null default 60 check (pause_score between 10 and 200),
  auto_pause boolean not null default true,
  name_check boolean not null default true,
  throwaway_check boolean not null default true,
  human_check boolean not null default false,
  updated_at timestamptz not null default now(), updated_by uuid);
insert into platform.shield_settings default values;

create table platform.mail_days (
  tenant_id uuid not null references public.tenants(id) on delete cascade,
  day date not null default current_date,
  sent int not null default 0,   -- counts towards the limit
  auto int not null default 0,   -- order confirmations and sign-in links, with their own equal limit, so strangers can't use up the company's
  held int not null default 0,   -- refused, not queued
  primary key (tenant_id, day));
create index mail_days_day on platform.mail_days (day);

create table platform.shield_companies (
  tenant_id uuid primary key references public.tenants(id) on delete cascade,
  paused boolean not null default false,
  why text check (why in ('name', 'score', 'admin')),
  note text, score int not null default 0, signals jsonb not null default '[]',
  daily_limit int check (daily_limit between 0 and 100000),
  allowed_until timestamptz, name_ok text,
  changed_at timestamptz not null default now(), changed_by uuid, scored_at timestamptz);

create table sysadmin.throwaway_domains (domain text primary key);
alter table sysadmin.throwaway_domains enable row level security;
revoke all on sysadmin.throwaway_domains from public, anon, authenticated;
insert into sysadmin.throwaway_domains select btrim(d) from unnest(string_to_array('mailinator.com,guerrillamail.com,guerrillamail.net,guerrillamail.org,guerrillamailblock.com,sharklasers.com,grr.la,10minutemail.com,10minutemail.net,20minutemail.com,temp-mail.org,temp-mail.io,tempmail.com,tempmail.net,tempmailo.com,tempail.com,tempr.email,tempinbox.com,throwawaymail.com,trashmail.com,trashmail.de,trashmail.net,trash-mail.com,yopmail.com,yopmail.fr,yopmail.net,getnada.com,nada.email,dispostable.com,maildrop.cc,mailnesia.com,mintemail.com,mohmal.com,moakt.com,fakeinbox.com,fakemail.net,emailondeck.com,mailcatch.com,mytemp.email,spamgourmet.com,spam4.me,discard.email,discardmail.com,burnermail.io,inboxkitten.com,mail-temp.com,mailpoof.com,minuteinbox.com,tmpmail.org,tmpmail.net,emailfake.com,generator.email,1secmail.com,1secmail.net,1secmail.org,harakirimail.com,incognitomail.org,jetable.org,mailexpire.com,mailforspam.com,mailnull.com,meltmail.com,mt2015.com,nospamfor.us,owlymail.com,pokemail.net,spambog.com,spambox.us,spamex.com,spamfree24.org,tempemail.co,tempemail.net,temporary-mail.net,wegwerfmail.de,wegwerfmail.net,wegwerfemail.de,zetmail.com,cock.li,anonbox.net,mailsac.com,luxusmail.org,smailpro.com,dropmail.me,10mail.org,33mail.com,byom.de,einrot.com,cuvox.de,dayrep.com,fleckens.hu,gustr.com,jourrapide.com,rhyta.com,superrito.com,teleworm.us,armyspy.com', ',')) d on conflict do nothing;

-- strict: held whenever the word appears, also glued to others (HSBCBank). Otherwise only when it is the whole name or reads like an official team.
create table platform.shield_names (word text primary key, kind text not null check (kind in ('own', 'money', 'brand', 'public')), strict boolean not null default true);
insert into platform.shield_names (word, kind, strict)
select btrim(w), k, s from (values
  ('own', true, 'erpjoy,erp joy,safdar technologies'),
  ('money', true, 'hsbc,barclays,lloyds bank,natwest,santander,monzo,revolut,starling bank,halifax bank,nationwide building society,citibank,jpmorgan,jp morgan,wells fargo,bank of america,deutsche bank,bnp paribas,standard chartered,emirates nbd,mashreq,al rajhi bank,paypal,mastercard,american express,western union,moneygram,coinbase,binance,klarna'),
  ('money', false, 'chase,wise,visa,stripe,halifax,nationwide,amex'),
  ('brand', true, 'microsoft,google,facebook,instagram,whatsapp,netflix,docusign,dropbox,quickbooks,salesforce,shopify,linkedin,fedex,dhl,openai'),
  ('brand', false, 'amazon,apple,meta,zoom,adobe,xero,ups,dpd,sage,oracle,tiktok'),
  ('public', true, 'hmrc,companies house,royal mail,inland revenue,internal revenue service'),
  ('public', false, 'europol,interpol,irs,usps,police,home office')
) v(k, s, words), unnest(string_to_array(words, ',')) w;

do $$ declare t text; begin
  foreach t in array array['shield_settings', 'mail_days', 'shield_companies', 'shield_names'] loop
    execute format('alter table platform.%I enable row level security', t);
    execute format('revoke all on platform.%I from public, anon, authenticated', t);
  end loop;
end $$;

-- The same helper as 9300: a bell, and an email if asked, for every platform admin
create or replace function platform.tell_admins(p_title text, p_body text, p_link text, p_key text, p_email boolean default false) returns void
language plpgsql security definer set search_path to '' as $$
declare a record; v_desk uuid := core.sales_desk();
begin
  for a in select s.user_id, u.email from sysadmin.admins s join auth.users u on u.id = s.user_id loop
    begin
      insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
      select v_desk, a.user_id, left(p_title, 200), left(p_body, 2000), p_link, p_key, 'platform'
      from public.tenant_members m where m.tenant_id = v_desk and m.user_id = a.user_id
      on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
      if p_email then perform docs.share_mail(v_desk, a.email, p_title, p_body || E'\n\n' || accounting.app_url() || p_link); end if;
    exception when others then raise warning 'tell_admins: %', sqlerrm;
    end;
  end loop;
end $$;

-- ------------------------------------------------------------------ Daily email limit
-- null = no limit: ErpJoy's own company, which sends the alerts. Practice companies send nothing, so they can't multiply a limit.
create function platform.mail_limit(p_tenant uuid) returns int language sql stable security definer set search_path to '' as $$
  select case when p_tenant = core.sales_desk() then null
    when exists (select 1 from sandbox.test_companies x where x.test_tenant_id = p_tenant) or exists (select 1 from integrations.sandboxes x where x.sandbox_tenant_id = p_tenant) then 0
    else coalesce((select c.daily_limit from platform.shield_companies c where c.tenant_id = p_tenant),
      case when sysadmin.tenant_plan(p_tenant) = 'free' then case when n.fresh then s.free_new else s.free_daily end
        else case when n.fresh then s.paid_new else s.paid_daily end end) end
  from platform.shield_settings s cross join lateral (select coalesce((select t.created_at > now() - make_interval(days => s.new_days) from public.tenants t where t.id = p_tenant), true) as fresh) n $$;

create function platform.mail_paused(p_tenant uuid) returns boolean language sql stable security definer set search_path to '' as $$
  select coalesce((select c.paused from platform.shield_companies c where c.tenant_id = p_tenant), false) and p_tenant is distinct from core.sales_desk() $$;

create function platform.mail_room(p_tenant uuid) returns int language sql stable security definer set search_path to '' as $$
  select case when platform.mail_paused(p_tenant) then 0
    else greatest(coalesce(platform.mail_limit(p_tenant), 1000000) - coalesce((select d.sent from platform.mail_days d where d.tenant_id = p_tenant and d.day = current_date), 0), 0) end $$;

-- What the company's shop and other automatic emails may still send today
create function platform.mail_auto_room(p_tenant uuid) returns int language sql stable security definer set search_path to '' as $$
  select case when platform.mail_paused(p_tenant) then 0
    else greatest(coalesce(platform.mail_limit(p_tenant), 1000000) - coalesce((select d.auto from platform.mail_days d where d.tenant_id = p_tenant and d.day = current_date), 0), 0) end $$;

create function platform.mail_ok(p_tenant uuid) returns boolean language sql stable security definer set search_path to '' as $$
  select platform.mail_room(p_tenant) > 0 $$;

-- Companies that can't send now. The senders ask once per run, not once per email, so a long queue stays quick.
create function platform.mail_full() returns uuid[] language sql stable security definer set search_path to '' as $$
  select coalesce(array_agg(x.id), '{}') from (
    select c.tenant_id as id from platform.shield_companies c where c.paused or c.daily_limit = 0
    union select d.tenant_id from platform.mail_days d where d.day = current_date and d.sent > 0) x
  where not platform.mail_ok(x.id) $$;

-- Takes one place in today's limit. False when the company is paused or the day is full; a refusal is counted unless the email stays in a queue.
create function platform.mail_take(p_tenant uuid, p_queued boolean default false) returns boolean language plpgsql volatile security definer set search_path to '' as $$
declare v_limit int; v_got boolean;
begin
  if p_tenant is null then return true; end if;
  v_limit := coalesce(platform.mail_limit(p_tenant), 1000000);
  insert into platform.mail_days (tenant_id) values (p_tenant) on conflict do nothing;
  if not platform.mail_paused(p_tenant) then
    update platform.mail_days set sent = sent + 1 where tenant_id = p_tenant and day = current_date and sent < v_limit returning true into v_got;
  end if;
  if v_got then return true; end if;
  if p_queued then return false; end if;
  update platform.mail_days set held = held + 1 where tenant_id = p_tenant and day = current_date;
  return false;
end $$;

-- Counts an email the first time it goes out, not on every retry
create function platform.mail_add_sends(p_ids bigint[]) returns void language sql volatile security definer set search_path to '' as $$
  insert into platform.mail_days as d (tenant_id, sent, auto) select s.tenant_id, count(*) filter (where s.kind <> 'transactional'), count(*) filter (where s.kind = 'transactional')
    from marketing.sends s where s.id = any (p_ids) and s.attempts = 1 group by 1
  on conflict (tenant_id, day) do update set sent = d.sent + excluded.sent, auto = d.auto + excluded.auto $$;

-- One sender at a time, so two of them can't each hold a company the other is waiting for
create function platform.mail_turn() returns void language sql volatile security definer set search_path to '' as $$
  select pg_advisory_xact_lock(hashtextextended('erpjoy-mail-turn', 0)) $$;

-- ------------------------------------------------------------------ Name check
-- Lower case, no accents, lookalike letters from other alphabets turned into ours. p_digits also reads 0 as o, 1 as l and so on.
create function platform.name_plain(p_name text, p_digits boolean) returns text language sql immutable set search_path to '' as $$
  select btrim(regexp_replace(translate(x.v, case when p_digits then '01345$@' else '' end, case when p_digits then 'oleassa' else '' end), '[^a-z]+', ' ', 'g'))
  from (select translate(regexp_replace(lower(normalize(coalesce(p_name, ''), nfkd)), '[\u0300-\u036f\u00ad\u200b-\u200f\u2060]', '', 'g'), 'аеорсухіѕјкмтвн', 'aeopcyxisjkmtbh') as v) x $$;

-- The protected name this looks like, or null
create function platform.name_like(p_name text) returns text language sql stable security definer set search_path to '' as $$
  with n as (select platform.name_plain(p_name, d) as spaced, replace(platform.name_plain(p_name, d), ' ', '') as joined from unnest(array[true, false]) d)
  select w.word from (select x.*, replace(x.word, ' ', '') as glued from platform.shield_names x) w, n
  where case when w.kind = 'own' or (w.strict and length(w.glued) >= 6) then strpos(n.joined, w.glued) > 0
    when w.strict then strpos(' ' || n.spaced || ' ', ' ' || w.word || ' ') > 0 or (length(w.glued) >= 4 and starts_with(n.joined, w.glued))
    else n.joined = w.glued or n.spaced ~ ('^(the )?' || w.word || ' (bank|pay|payments?|billing|accounts?|support|security|help|helpdesk|service|services|team|verification|refunds?|uk|usa|inc|llc|ltd|limited|customer service)\M') end
  order by (w.kind = 'own') desc, length(w.word) desc limit 1 $$;

create function platform.shield_name_check() returns trigger language plpgsql security definer set search_path to '' as $$
declare v_like text;
begin
  if tg_op = 'UPDATE' and new.name is not distinct from old.name then return null; end if;
  if not (select s.name_check from platform.shield_settings s) or exists (select 1 from sysadmin.admins where user_id = auth.uid()) then return null; end if;
  v_like := platform.name_like(new.name);
  if v_like is null or exists (select 1 from platform.shield_companies c where c.tenant_id = new.id and c.name_ok = new.name) then
    -- A clean name lifts a pause that was only about the name
    update platform.shield_companies set paused = false, why = null, note = null, changed_at = now(), changed_by = null where tenant_id = new.id and paused and why = 'name';
    return null;
  end if;
  insert into platform.shield_companies as c (tenant_id, paused, why, note) values (new.id, true, 'name', format('The name looks like "%s"', v_like))
  on conflict (tenant_id) do update set paused = true, why = 'name', note = excluded.note, changed_at = now(), changed_by = null where not c.paused or c.why = 'name';
  return null;
exception when others then
  raise warning 'shield_name_check: %', sqlerrm;   -- a fault here must never stop a company being made
  return null;
end $$;
create trigger shield_name_check after insert or update of name on public.tenants for each row execute function platform.shield_name_check();

-- The name people see on a campaign or a chat reply can be typed freely, so it gets the same check. Runs before the change is saved.
create function platform.shield_sender_check() returns trigger language plpgsql security definer set search_path to '' as $$
declare v_name text := to_jsonb(new) ->> tg_argv[0]; v_company text; v_like text;
begin
  if v_name is null or (tg_op = 'UPDATE' and v_name is not distinct from to_jsonb(old) ->> tg_argv[0]) or not (select s.name_check from platform.shield_settings s) then return new; end if;
  v_like := platform.name_like(v_name);
  if v_like is null then return new; end if;
  select t.name into v_company from public.tenants t where t.id = new.tenant_id;
  -- An approved company may of course use its own name
  if platform.name_like(v_company) = v_like and not platform.mail_paused(new.tenant_id) then return new; end if;
  raise exception 'The sender name looks like "%". Use your own company''s name.', v_like using errcode = '22023';
end $$;
create trigger shield_sender_check before insert or update of from_name on marketing.campaigns for each row execute function platform.shield_sender_check('from_name');
create trigger shield_sender_check before insert or update of from_name on marketing.settings for each row execute function platform.shield_sender_check('from_name');
create trigger shield_sender_check before insert or update of display_name on chat.email_inboxes for each row execute function platform.shield_sender_check('display_name');

-- ------------------------------------------------------------------ Risk score
create function platform.shield_signals(p_tenant uuid) returns jsonb language sql stable security definer set search_path to '' as $$
  with t as (select x.id, x.name, x.created_at > now() - make_interval(days => s.new_days) as fresh, sysadmin.tenant_plan(x.id) = 'free' as free from public.tenants x, platform.shield_settings s where x.id = p_tenant),
  owners as (select m.user_id, u.email from public.tenant_members m join auth.users u on u.id = m.user_id where m.tenant_id = p_tenant and m.role = 'owner'),
  -- Only email the company chose to send. Order confirmations go to whatever address a stranger typed, so they prove nothing.
  mail as (select count(*) as n, count(*) filter (where s.bounced_at is not null) as bounced, count(*) filter (where s.complained_at is not null) as complained
    from marketing.sends s where s.tenant_id = p_tenant and s.kind <> 'transactional' and s.sent_at > now() - interval '7 days'),
  shared as (select count(distinct split_part(c.email, '@', 2)) as places, count(*) filter (where c.message ~* '(https?://|www\.)') as links
    from docs.contract_shares c where c.tenant_id = p_tenant and c.created_at > now() - interval '1 day')
  select coalesce(jsonb_agg(jsonb_build_object('points', s.points, 'text', s.what) order by s.points desc), '[]') from (
    select 10 as points, 'New free company' as what from t where fresh and free
    union all select 40, c.note from platform.shield_companies c where c.tenant_id = p_tenant and c.paused and c.why = 'name'
    union all select 25, 'The owner signed up with a throwaway email address' where exists (select 1 from owners o join sysadmin.throwaway_domains d on d.domain = lower(split_part(o.email, '@', 2)))
    union all select 15, 'Reached the daily email limit' where exists (select 1 from platform.mail_days d where d.tenant_id = p_tenant and d.day = current_date and d.sent >= platform.mail_limit(p_tenant))
    union all select case when bounced * 4 >= n then 50 else 30 end, format('%s of %s campaign emails came back this week', bounced, n) from mail where n >= 20 and bounced * 10 >= n
    union all select 40, format('%s people marked its campaigns as spam this week', complained) from mail where complained >= 5 and complained * 200 >= n
    union all select 20, format('Shared contracts with %s different organisations in a day', places) from shared, t where places >= 15 and t.fresh
    union all select 25, format('%s contract messages today contain web links', links) from shared, t where links >= 5 and t.fresh and t.free
    union all select 40, 'The owner signs in from the same internet address as a company you stopped' where exists (
      select 1 from auth.sessions a join owners o on o.user_id = a.user_id join auth.sessions b on b.ip = a.ip and b.user_id <> a.user_id
        join public.tenant_members m on m.user_id = b.user_id and m.role = 'owner' and m.tenant_id <> p_tenant
        join platform.shield_companies c on c.tenant_id = m.tenant_id and c.paused and c.why = 'admin'
      where a.created_at > now() - interval '30 days' and b.created_at > now() - interval '30 days')
  ) s $$;

-- Scores the companies that are new, sending or being watched. Only new or free companies are paused without a person deciding:
-- a paying customer of some standing gets no surprise, the admins get an alert instead.
create function platform.shield_scan() returns int language plpgsql volatile security definer set search_path to '' as $$
declare s platform.shield_settings; t record; v_signals jsonb; v_score int; v_high boolean; v_pause boolean; v_told int := 0;
begin
  select * into s from platform.shield_settings;
  delete from platform.mail_days where day < current_date - 60;
  for t in select x.id, x.name, c.paused, c.why, c.allowed_until, c.changed_at, sysadmin.tenant_plan(x.id) = 'free' or x.created_at > now() - make_interval(days => s.new_days) as young
    from public.tenants x left join platform.shield_companies c on c.tenant_id = x.id
    where x.is_active is not false and x.id is distinct from core.sales_desk()
      and (c.paused or c.score > 10 or x.created_at > now() - make_interval(days => s.new_days) or exists (select 1 from platform.mail_days d where d.tenant_id = x.id and d.day >= current_date - 1))
      and platform.env_of(x.id) = 'live'
  loop
    v_signals := platform.shield_signals(t.id);
    select coalesce(sum((e->>'points')::int), 0) into v_score from jsonb_array_elements(v_signals) e;
    if v_score <= 10 and t.paused is null then continue; end if;   -- being new is not worth a line on the screen
    v_high := v_score >= s.pause_score and not coalesce(t.paused, false);
    v_pause := v_high and s.auto_pause and t.young and coalesce(t.allowed_until, '-infinity') < now();
    insert into platform.shield_companies as c (tenant_id, score, signals, scored_at, paused, why, note)
      values (t.id, v_score, v_signals, now(), v_pause, case when v_pause then 'score' end, case when v_pause then 'Risk score ' || v_score end)
    on conflict (tenant_id) do update set score = excluded.score, signals = excluded.signals, scored_at = now(),
      paused = c.paused or v_pause, why = case when v_pause then 'score' else c.why end, note = case when v_pause then excluded.note else c.note end,
      changed_at = case when v_pause then now() else c.changed_at end, changed_by = case when v_pause then null else c.changed_by end;
    if v_high or (t.paused and t.why = 'name') then
      perform platform.shield_tell(t.id, t.name, v_score, v_signals, v_pause, v_high, t.changed_at);
      v_told := v_told + 1;
    end if;
  end loop;
  return v_told;
end $$;

-- One message per pause, and one a day while a company that was not paused stays above the limit
create function platform.shield_tell(p_tenant uuid, p_name text, p_score int, p_signals jsonb, p_paused_now boolean, p_high boolean, p_since timestamptz) returns void
language sql volatile security definer set search_path to '' as $$
  select platform.tell_admins(
    case when p_high and not p_paused_now then format('Please look at %s', left(p_name, 80)) else format('Email is on hold for %s', left(p_name, 80)) end,
    case when p_high then 'Its risk score reached ' || p_score || '. ' else 'Its name needs your approval. ' end || coalesce((select string_agg(e->>'text', '. ') || '. ' from jsonb_array_elements(p_signals) e), '')
      || case when p_high and not p_paused_now then 'It can still send. Pause it if this looks wrong.' else 'Nothing was deleted. Allow it or close the company.' end,
    '/dashboard/platform/abuse-shield',
    'shield:' || p_tenant || ':' || case when p_high and not p_paused_now then current_date::text else extract(epoch from case when p_paused_now then now() else p_since end)::bigint::text end, false) $$;

-- The shared every-minute job only takes plain calls, so the quarter-hour lives here
create function platform.shield_tick() returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if extract(minute from now())::int % 15 = 7 then perform platform.shield_scan(); end if;
end $$;
insert into sysadmin.minute_batch (jobname, command, position) values ('abuse-shield', 'select platform.shield_tick()', 130);

-- ------------------------------------------------------------------ Admin screen
create function public.platform_shield(p_env text) returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform sysadmin.require_admin();
  perform platform.cc_check_env(p_env);
  return jsonb_build_object(
    'settings', (select to_jsonb(s) - 'id' - 'updated_by' from platform.shield_settings s),
    'totals', (select jsonb_build_object('sent', coalesce(sum(d.sent + d.auto), 0), 'held', coalesce(sum(d.held), 0),
      'paused', (select count(*) from platform.shield_companies c where c.paused and c.tenant_id is distinct from core.sales_desk() and platform.env_of(c.tenant_id) = p_env)) from platform.mail_days d where d.day = current_date and platform.env_of(d.tenant_id) = p_env),
    'companies', coalesce((select jsonb_agg(r.j order by r.paused desc, r.score desc, r.sent desc) from (
      select coalesce(c.paused, false) as paused, coalesce(c.score, 0) as score, coalesce(d.sent, 0) as sent, jsonb_build_object(
        'id', t.id, 'name', t.name, 'plan', sysadmin.tenant_plan(t.id), 'created_at', t.created_at, 'paused', coalesce(c.paused, false), 'why', c.why, 'note', c.note,
        'score', coalesce(c.score, 0), 'signals', coalesce(c.signals, '[]'), 'own_limit', c.daily_limit, 'limit', platform.mail_limit(t.id), 'sent', coalesce(d.sent, 0), 'auto', coalesce(d.auto, 0), 'held', coalesce(d.held, 0),
        'allowed_until', case when c.allowed_until > now() then c.allowed_until end, 'changed_at', c.changed_at, 'lifecycle', platform.lifecycle_state(t.id)) as j
      from public.tenants t left join platform.shield_companies c on c.tenant_id = t.id left join platform.mail_days d on d.tenant_id = t.id and d.day = current_date
      where (c.tenant_id is not null or d.tenant_id is not null) and t.id is distinct from core.sales_desk() and platform.env_of(t.id) = p_env
      order by 1 desc, 2 desc, 3 desc limit 200) r), '[]'));
end $$;

create function public.platform_shield_set(p_tenant uuid, p_action text, p_note text default null, p_limit int default null) returns void
language plpgsql volatile security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); v_name text; v_note text := left(btrim(coalesce(p_note, '')), 300);
begin
  select name into v_name from public.tenants where id = p_tenant;
  if not found then raise exception 'Company not found'; end if;
  if p_action is null or p_action not in ('allow', 'pause', 'limit') then raise exception 'Unknown action'; end if;
  if p_action = 'pause' and length(v_note) < 3 then raise exception 'Say why in a few words' using errcode = '22023'; end if;
  if p_action = 'pause' and p_tenant = core.sales_desk() then raise exception 'This is ErpJoy''s own company, so it can''t be paused'; end if;
  if p_action = 'limit' and p_limit is not null and p_limit not between 0 and 100000 then raise exception 'The limit must be 0 to 100,000' using errcode = '22023'; end if;
  insert into platform.shield_companies (tenant_id) values (p_tenant) on conflict do nothing;
  if p_action = 'allow' then
    -- The name is approved as it is now; a new name is checked again. After a score pause or your own, the score may not pause it
    -- for 30 days, but you still hear about it. Approving a name gives no such pass.
    update platform.shield_companies set paused = false, why = null, note = null, name_ok = v_name, allowed_until = case when why = 'name' then allowed_until else now() + interval '30 days' end, changed_at = now(), changed_by = v_admin where tenant_id = p_tenant;
  elsif p_action = 'pause' then
    update platform.shield_companies set paused = true, why = 'admin', note = v_note, allowed_until = null, changed_at = now(), changed_by = v_admin where tenant_id = p_tenant;
  else
    update platform.shield_companies set daily_limit = p_limit where tenant_id = p_tenant;
  end if;
  perform sysadmin.log('shield_' || p_action, null, p_tenant, jsonb_build_object('note', nullif(v_note, ''), 'limit', p_limit));
end $$;

create function public.platform_shield_save(p jsonb) returns void language plpgsql volatile security definer set search_path to '' as $$
declare v_admin uuid := sysadmin.require_admin(); s platform.shield_settings;
begin
  select * into s from platform.shield_settings for update;
  s := jsonb_populate_record(s, coalesce(p, '{}') - 'id' - 'updated_at' - 'updated_by');
  if s.free_new > s.free_daily or s.paid_new > s.paid_daily then raise exception 'The limit for new companies can''t be higher than the usual one' using errcode = '22023'; end if;
  update platform.shield_settings set free_new = s.free_new, free_daily = s.free_daily, paid_new = s.paid_new, paid_daily = s.paid_daily, new_days = s.new_days, pause_score = s.pause_score,
    auto_pause = s.auto_pause, name_check = s.name_check, throwaway_check = s.throwaway_check, human_check = s.human_check, updated_at = now(), updated_by = v_admin;
  perform sysadmin.log('shield_settings', null, null, coalesce(p, '{}'));
end $$;

-- What the company's own people see. The reason is kept general, so it doesn't teach anyone how to get round it.
create function public.sending_status(p_tenant uuid) returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_limit int;
begin
  perform accounting.require_member(p_tenant);
  if platform.mail_paused(p_tenant) then
    return jsonb_build_object('state', 'paused', 'name', (select c.why = 'name' from platform.shield_companies c where c.tenant_id = p_tenant));
  end if;
  v_limit := platform.mail_limit(p_tenant);
  return jsonb_build_object('state', case when platform.mail_ok(p_tenant) then 'ok' else 'full' end, 'limit', v_limit);
end $$;

-- ------------------------------------------------------------------ Put the limit into the functions that send
-- Changes only the few words named here, so later work in these functions is kept. Stops if the text is not found exactly once.
create function platform.shield_patch(p_fn text, p_find text, p_new text) returns void language plpgsql set search_path to '' as $$
declare v_def text; v_n int;
begin
  if to_regproc(p_fn) is null then raise exception 'Function % is missing', p_fn; end if;
  v_def := pg_get_functiondef(to_regproc(p_fn));
  v_n := regexp_count(v_def, p_find);
  if v_n <> 1 then raise exception 'Expected one match in %, found % for %', p_fn, v_n, p_find; end if;
  execute regexp_replace(v_def, p_find, p_new);
end $$;
revoke all on function platform.shield_patch(text, text, text) from public, anon, authenticated;

do $$ declare f text; begin
  foreach f in array array['chat.email_send_queue', 'accounting.send_reminders', 'accounting.send_receipt_emails', 'accounting.ps_send_permit_emails', 'scheduler.send_booking_reminders', 'marketing.send_queue'] loop
    perform platform.shield_patch(f, '^(.*?\n\s*)(BEGIN)(\s)', '\1\2 /*shield*/ PERFORM platform.mail_turn(); /*shield-end*/\3');
    continue when f = 'marketing.send_queue';
    perform platform.shield_patch(f, '(WHERE ([gm])\.status = ''queued'')', '\1 /*shield*/ AND NOT \2.tenant_id = ANY ((SELECT platform.mail_full())::uuid[]) /*shield-end*/');
    perform platform.shield_patch(f, '(LIMIT 50\s+LOOP)', '\1 /*shield*/ CONTINUE WHEN NOT platform.mail_take(r.tenant_id, true); /*shield-end*/');
  end loop;
  perform platform.shield_patch('docs.share_mail', '(select name into org from public\.tenants)', '/*shield*/ if not platform.mail_take(p_tenant) then return false; end if; /*shield-end*/ \1');
  perform platform.shield_patch('crm.start_email', '(INSERT INTO crm\.emails \()', '/*shield*/ IF NOT platform.mail_take(p_tenant) THEN RAISE EXCEPTION ''Your company can''''t send more email right now. The bar at the top of ErpJoy says why.''; END IF; /*shield-end*/ \1');
  perform platform.shield_patch('docs.sign_verify_send', '(v_req := net\.http_post)', '/*shield*/ IF platform.mail_paused(r.tenant_id) THEN RAISE EXCEPTION ''Codes can''''t be emailed right now. Ask the sender for help.''; END IF; /*shield-end*/ \1');
  perform platform.shield_patch('docs.sign_mail', '(v_ok := docs\.share_mail\(p_request\.tenant_id, p_to, p_subject, p_text\);)', '\1 /*shield*/ if not v_ok and not platform.mail_ok(p_request.tenant_id) then v_why := ''This company''''s email is on hold or today''''s limit is reached, so copy the link and send it yourself''; end if; /*shield-end*/');
  perform platform.shield_patch('hr.candidate_mail', '(if not v_ok then v_why := ''Email is not set up for this company''; end if;)', '\1 /*shield*/ if not v_ok and not platform.mail_ok(p_person.tenant_id) then v_why := ''This company''''s email is on hold or today''''s limit is reached''; end if; /*shield-end*/');
  -- Campaigns share the daily limit; order confirmations and sign-in links have an equal one of their own
  perform platform.shield_patch('marketing.send_queue', '(greatest\(coalesce\(st\.daily_limit.*?, 0\))(\s+AS room\M)', '/*shield*/ least(platform.mail_room(q.tenant_id), /*shield-end*/ \1 /*shield*/ ) /*shield-end*/\2 /*shield*/, platform.mail_auto_room(q.tenant_id) AS auto_room /*shield-end*/');
  -- Without this the limit is worked out again for every waiting email: minutes instead of a moment with a long queue
  perform platform.shield_patch('marketing.send_queue', '(WITH\s+quota\s+AS)(\s+\()', '\1 /*shield*/ MATERIALIZED /*shield-end*/\2');
  perform platform.shield_patch('marketing.send_queue', '(q\.room,)', '\1 /*shield*/ q.auto_room, /*shield-end*/');
  perform platform.shield_patch('marketing.send_queue', '(WHERE\s+)(kind = ''transactional'' OR n <= room)', '\1/*shield*/ (kind <> ''transactional'' OR n <= auto_room) AND ( /*shield-end*/ \2 /*shield*/ ) /*shield-end*/');
  perform platform.shield_patch('marketing.send_queue', '(SET status = ''sending'', request_id = request, sent_at = now\(\), attempts = attempts \+ 1\s+WHERE id = ANY \(ids\);)', '\1 /*shield*/ PERFORM platform.mail_add_sends(ids); /*shield-end*/');
end $$;

do $$ declare f regprocedure; begin
  for f in select p.oid::regprocedure from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'platform' and p.proname in ('tell_admins', 'mail_limit', 'mail_paused', 'mail_room', 'mail_ok', 'mail_auto_room', 'mail_full', 'mail_take', 'mail_turn', 'mail_add_sends', 'name_plain', 'name_like', 'shield_name_check', 'shield_signals', 'shield_scan', 'shield_tell', 'shield_tick', 'shield_sender_check'))
       or (n.nspname = 'public' and p.proname in ('platform_shield', 'platform_shield_set', 'platform_shield_save', 'sending_status')) loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $$;
grant execute on function public.platform_shield(text), public.platform_shield_set(uuid, text, text, int), public.platform_shield_save(jsonb), public.sending_status(uuid) to authenticated;
commit;
notify pgrst, 'reload schema';
