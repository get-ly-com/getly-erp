-- 9340 Abuse Shield, part 2: the public doors. Throwaway emails, the robot check, limits per visitor on public forms,
-- and people who unsubscribed stay unsubscribed. Needs 9330.
-- Undo: supabase/rollback/9340_abuse_shield_doors_down.sql
begin;
set local lock_timeout = '5s';

create table sysadmin.human_checks (user_id uuid primary key references auth.users(id) on delete cascade, at timestamptz not null default now());
alter table sysadmin.human_checks enable row level security;
revoke all on sysadmin.human_checks from public, anon, authenticated;

-- Our server calls this after Cloudflare said the visitor is a person. The browser has no key, so it can't.
create function public.srv_human_checked(p_key text) returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if sysadmin.server_key_check(p_key) is null then raise exception 'The robot check is not set up on this server yet' using errcode = '42501'; end if;
  if auth.uid() is null then raise exception 'Not signed in' using errcode = '42501'; end if;
  insert into sysadmin.human_checks (user_id) values (auth.uid()) on conflict (user_id) do update set at = now();
end $$;
-- srv_app_domain_ was missing since 9060: without it no server key could finish a check of a company's own web address
update sysadmin.server_keys set scopes = scopes || array['public.srv_human_', 'public.srv_app_domain_'] where retired_at is null and not 'public.srv_human_' = any (scopes);

create function public.signup_needs_human() returns boolean language sql stable security definer set search_path to '' as $$
  select s.human_check from platform.shield_settings s $$;

-- At most 20 in ten minutes from one visitor to one company's form. Separate per form link, so a crowd on one wifi at a school or
-- a funeral home is not stopped by someone else's form. Calls that don't come from the web (jobs, tests) have no headers and pass.
create function platform.form_guard(p_form text, p_link text) returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  if nullif(current_setting('request.headers', true), '') is null then return; end if;
  perform platform.public_throttle('form:' || p_form || ':' || md5(coalesce(p_link, '')), 20, 1000000, interval '10 minutes');
end $$;

revoke all on function public.srv_human_checked(text), public.signup_needs_human(), platform.form_guard(text, text) from public, anon, authenticated;
grant execute on function public.srv_human_checked(text) to anon, authenticated;
grant execute on function public.signup_needs_human() to authenticated;

do $$ declare f record; begin
  -- Forms the visitor's own browser calls. Forms that go through our server are limited per visitor there.
  for f in select * from (values ('public.help_submit', 'help'), ('marketing.page_submit', 'page'), ('workforce.careers_apply', 'careers'), ('commerce.shop_ask_question', 'question'),
    ('commerce.shop_notify_stock', 'stock'), ('public.school_apply', 'school'), ('accounting.supplier_signup_submit', 'supplier'), ('public.funeral_condolence', 'condolence'),
    ('public.getly_join_waitlist', 'waitlist')) v(fn, form) loop
    perform platform.shield_patch(f.fn, '^(.*?\n\s*)([Bb][Ee][Gg][Ii][Nn])(\s)', '\1\2 /*shield*/ PERFORM platform.form_guard(''' || f.form || ''', $1::text); /*shield-end*/\3');
  end loop;
  perform platform.shield_patch('public.getly_join_waitlist', '(select \* into r from public\.getly_waitlist where email = p_email;)',
    '/*shield*/ if p_email is null or length(p_email) > 254 or p_email !~ ''^[^@\\s]+@[^@\\s]+[.][^@\\s]+$'' then raise exception ''Enter a valid email address''; end if; /*shield-end*/ \1');

  perform platform.shield_patch('marketing.newsletter_signup', '(INSERT INTO marketing\.newsletter_signups)',
    '/*shield*/ IF NOT platform.public_throttle(''newsletter:'' || p_tenant_id, 100, 1000, interval ''1 hour'') THEN RETURN jsonb_build_object(''error'', ''Lots of people are signing up right now. Please try again later.''); END IF; /*shield-end*/ \1');
  perform platform.shield_patch('marketing.newsletter_signup', '(unsubscribed_at =\s+)(NULL)', '\1/*shield*/ CASE WHEN true THEN marketing.newsletter_signups.unsubscribed_at ELSE /*shield-end*/ \2 /*shield*/ END /*shield-end*/');
  perform platform.shield_patch('marketing.page_submit', '(DO UPDATE SET status =\s+)(''subscribed'')',
    '\1/*shield*/ CASE WHEN marketing.consents.status IN (''unsubscribed'', ''bounced'') THEN marketing.consents.status ELSE /*shield-end*/ \2 /*shield*/ END /*shield-end*/');
  perform platform.shield_patch('marketing.set_cookie_consent', '(INSERT INTO marketing\.cookie_consents)',
    '/*shield*/ IF NOT platform.public_throttle(''cookies'', 5000, 100000, interval ''1 hour'') THEN RETURN QUERY SELECT false, NULL::uuid; RETURN; END IF; /*shield-end*/ \1');

  perform platform.shield_patch('sysadmin.signup_block', '(v_domain := sysadmin\.company_mail_domain\(v_email\);)',
    '/*shield*/ if (select s.throwaway_check from platform.shield_settings s) and exists (select 1 from sysadmin.throwaway_domains d where split_part(v_email, ''@'', 2) = d.domain or right(split_part(v_email, ''@'', 2), length(d.domain) + 1) = ''.'' || d.domain) then return ''Please use a lasting email address. Throwaway inboxes can''''t open a company.''; end if; /*shield-end*/ \1');
  perform platform.shield_patch('public.create_tenant', '(v_limit := sysadmin\.company_limit\(auth\.uid\(\)\);)',
    '/*shield*/ if public.signup_needs_human() and not exists (select 1 from sysadmin.human_checks h where h.user_id = auth.uid() and h.at > now() - interval ''1 hour'') and not exists (select 1 from sysadmin.admins where user_id = auth.uid()) then raise exception ''Please finish the robot check first.''; end if; /*shield-end*/ \1');
end $$;
commit;
notify pgrst, 'reload schema';
