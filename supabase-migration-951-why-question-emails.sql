-- 951: email for "Ask why" questions and answers (950)
--
-- A question from the owner is a direct ask, so it emails by default. New notification category 'questions'
-- ("Questions for you"): email right away unless the person turns it off in Setup > Notifications.
-- - core.notification_categories gains the row (sort 0, shown first)
-- - core.notification_route: no saved preference + category 'questions' -> queue an instant email
-- - core.notification_prefs_get shows 'Right away' as the default for it
-- - analytics.ceo_ask_why / ceo_answer_why tag their notifications 'questions'
-- The existing cron (notification-emails, every 5 minutes) builds and sends the email through Resend.
-- Functions are patched in place (pg_get_functiondef + replace) so other sessions' later edits are kept;
-- each patch fails loudly if its anchor text is missing.

create or replace function core.notification_categories()
returns table(key text, label text, hint text, locked boolean, sort integer)
language sql immutable set search_path = '' as $function$
  VALUES
    ('questions', 'Questions for you', 'When someone asks you why a number moved, and the answers to your questions. Email is on unless you turn it off', false, 0),
    ('sales', 'Sales and customers', 'Deals, quotes, leads, customer health and partners', false, 1),
    ('finance', 'Money', 'Invoices, bills, payments, spend and travel', false, 2),
    ('people', 'People and HR', 'Leave, overtime, loans, rota, reviews and contractors', false, 3),
    ('operations', 'Stock and operations', 'Stock, orders, the shop, field jobs and devices', false, 4),
    ('projects', 'Projects and calendar', 'Projects, tasks, time and bookings', false, 5),
    ('documents', 'Documents and contracts', 'Contracts, signatures and shared files', false, 6),
    ('governance', 'Governance and risk', 'Policies, risks, incidents and speak-up cases', false, 7),
    ('messages', 'Messages and social', 'Chat, the team inbox, discussions and social posts', false, 8),
    ('marketing', 'Marketing', 'Campaigns, events and journeys', false, 9),
    ('system', 'Assistant and connections', 'Suggestions from the assistant, connected apps and reports', false, 10),
    ('security', 'Security and access', 'Access changes and account alerts. These always show in the app', true, 11),
    ('general', 'Everything else', 'Alerts that don''t belong to one area', false, 12)
$function$;

do $$
declare d text; n text;
begin
  -- routing trigger: default email for questions
  d := pg_get_functiondef('core.notification_route()'::regprocedure);
  n := replace(d, 'IF NOT FOUND THEN RETURN NEW; END IF;',
    'IF NOT FOUND THEN
      IF NEW.category = ''questions'' THEN
        INSERT INTO core.notification_outbox (tenant_id, user_id, category, mode, title, body, link, dedupe_key)
        VALUES (NEW.tenant_id, NEW.user_id, NEW.category, ''instant'', left(NEW.title, 200), left(NEW.body, 1000), left(NEW.link, 500), NEW.dedupe_key)
        ON CONFLICT (tenant_id, user_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING;
      END IF;
      RETURN NEW;
    END IF;');
  if n = d then raise exception '951: anchor missing in core.notification_route'; end if;
  execute n;

  -- preferences screen: show the default
  d := pg_get_functiondef('core.notification_prefs_get(uuid)'::regprocedure);
  n := replace(d, '''email'', coalesce(p.email, ''off'')', '''email'', coalesce(p.email, CASE WHEN c.key = ''questions'' THEN ''instant'' ELSE ''off'' END)');
  if n = d then raise exception '951: anchor missing in core.notification_prefs_get'; end if;
  execute n;

  -- tag why-question notifications
  d := pg_get_functiondef('analytics.ceo_ask_why(uuid,text,uuid,text,text)'::regprocedure);
  n := replace(d, '''why:'' || v_id, null, now()', '''why:'' || v_id, ''questions'', now()');
  if n = d then raise exception '951: anchor missing in analytics.ceo_ask_why'; end if;
  execute n;

  d := pg_get_functiondef('analytics.ceo_answer_why(uuid,uuid,text,text)'::regprocedure);
  n := replace(d, '''why-answer:'' || p_id, null, now()', '''why-answer:'' || p_id, ''questions'', now()');
  if n = d then raise exception '951: anchor missing in analytics.ceo_answer_why'; end if;
  execute n;
end $$;
