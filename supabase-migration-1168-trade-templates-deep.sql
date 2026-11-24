-- 1168: hyper-personal templates per trade, all by rules from the trade's own data.
-- From core.industry_screens (7-19 work screens per trade):
--   industries/document/form_<screen>   a form with that screen's fields and choices
--   crm/email/send_<screen>             customer email with the screen's fields (customer-linked screens)
--   industries/report/total_<screen>    running total by customer or item (screens with a balance)
-- From marketing.landing_templates (the trade's own pitch):
--   crm/email/trade_welcome             welcome in the trade's words (headline, intro, what we offer)
--   chat/canned/trade_faq               answers to the trade's common questions
--   crm/workflow/trade_journey          how a customer gets started with this trade
--   social/post/trade_posts             post ideas from what the trade offers
-- New keys, so hand-written sector and pack templates stay. Rerun by core.generate_trade_templates.

create or replace function core.generate_trade_templates_deep()
returns integer language plpgsql security definer set search_path to '' as $$
declare v_n integer;
begin
  -- Work screens
  insert into core.module_templates(scope, module_key, kind, key, title, body, generated)
  select x.code, g.module_key, g.kind, g.key, g.title, g.body, true
    from core.industry_taxonomy x
    join core.industry_screens s on s.code = x.code
    cross join lateral jsonb_array_elements(s.screens) sc
    cross join lateral (
      select 'industries' module_key, 'document' kind, left('form_' || (sc->>'code'), 60) key, (sc->>'name') || ' form' title,
             jsonb_build_object(
               'sections', (select jsonb_agg((f->>'label')
                                || case when f->>'required' = 'true' then ' (required)' else '' end
                                || case when jsonb_typeof(f->'options') = 'array'
                                        then ': ' || (select string_agg(o, ' / ') from jsonb_array_elements_text(f->'options') o) else '' end
                                order by fi.n)
                            from jsonb_array_elements(sc->'fields') with ordinality fi(f, n)),
               'fields', (select jsonb_agg(f->>'key') from jsonb_array_elements(sc->'fields') f)) body
      where jsonb_array_length(coalesce(sc->'fields', '[]')) > 0
      union all
      select 'crm', 'email', left('send_' || (sc->>'code'), 60), 'Send: ' || lower(sc->>'name'),
             jsonb_build_object('subject', 'Your ' || lower(sc->>'name') || ' from {company}',
               'body', 'Hello {name},' || E'\n\n' || 'Here is your ' || lower(sc->>'name') || ':' || E'\n\n'
                 || (select string_agg((f->>'label') || ': {f:' || (f->>'key') || '}', E'\n') from jsonb_array_elements(sc->'fields') f)
                 || E'\n\n' || 'If anything looks wrong, just reply to this email.' || E'\n\n' || '{company}')
      where sc->>'link' = 'customer' and jsonb_array_length(coalesce(sc->'fields', '[]')) > 0
        -- internal paperwork is never emailed to the customer
        and lower(sc->>'name') !~ '(staff|employee|worker|crew|driver|accident|injur|incident|training|hygiene|audit|inspection|maintenance|cleaning|feedback|complaint|review|risk|safety|near miss|disciplin|payroll|timesheet|rota|shift)'
      union all
      select 'industries', 'report', left('total_' || (sc->>'code'), 60),
             coalesce(sc->'balance'->>'label', sc->>'name') || ' by ' || case sc->>'link' when 'customer' then '{customer}' when 'item' then '{item}' else 'month' end,
             jsonb_build_object('measures', jsonb_build_array(coalesce(sc->'balance'->>'out', sc->'balance'->>'in', 'count')),
               'group_by', case sc->>'link' when 'customer' then 'customer' when 'item' then 'item' else 'month' end,
               'period', 'month', 'screen', sc->>'code')
      where jsonb_typeof(sc->'balance') = 'object'
    ) g
   where x.level = 3
  on conflict (scope, module_key, kind, key) do nothing;
  get diagnostics v_n = row_count;

  -- The trade's own pitch (first landing template)
  insert into core.module_templates(scope, module_key, kind, key, title, body, generated)
  select x.code, g.module_key, g.kind, g.key, g.title, g.body, true
    from core.industry_taxonomy x
    join marketing.landing_templates l on l.code = x.code
    cross join lateral (select l.templates->0 as t) lt
    cross join lateral (select (select b from jsonb_array_elements(lt.t->'blocks') b where b->>'type' = 'hero' limit 1) hero,
                               (select b from jsonb_array_elements(lt.t->'blocks') b where b->>'type' = 'features' limit 1) feat,
                               (select b from jsonb_array_elements(lt.t->'blocks') b where b->>'type' = 'steps' limit 1) steps,
                               (select b from jsonb_array_elements(lt.t->'blocks') b where b->>'type' = 'faq' limit 1) faq) bl
    cross join lateral (
      select 'crm' module_key, 'email' kind, 'trade_welcome' key, 'Welcome, in your words' title,
             jsonb_build_object('subject', coalesce(bl.hero->>'heading', 'Welcome to {company}'),
               'body', 'Hello {name},' || E'\n\n' || coalesce(bl.hero->>'text', 'Thank you for choosing {company}.')
                 || coalesce(E'\n\nWhat you get with us:\n' || (select string_agg('- ' || (i->>'title') || ': ' || (i->>'text'), E'\n') from jsonb_array_elements(bl.feat->'items') i), '')
                 || E'\n\n' || 'Reply any time if you have a question.' || E'\n\n' || '{company}') body
      where bl.hero is not null
      union all
      select 'chat', 'canned', 'trade_faq', 'Answers to common questions',
             jsonb_build_object('replies', (select jsonb_agg((i->>'title') || ' ' || (i->>'text')) from jsonb_array_elements(bl.faq->'items') i))
      where jsonb_array_length(coalesce(bl.faq->'items', '[]')) > 0
      union all
      select 'crm', 'workflow', 'trade_journey', 'How a new {customer} gets started',
             jsonb_build_object('steps', (select jsonb_agg((i->>'title') || ': ' || (i->>'text')) from jsonb_array_elements(bl.steps->'items') i))
      where jsonb_array_length(coalesce(bl.steps->'items', '[]')) > 0
      union all
      select 'social', 'post', 'trade_posts', 'Post ideas for your trade',
             jsonb_build_object('ideas', (select jsonb_agg('Show it: ' || (i->>'title') || '. ' || (i->>'text')) from jsonb_array_elements(bl.feat->'items') i)
               || coalesce((select jsonb_agg('Answer it: ' || (i->>'title')) from jsonb_array_elements(bl.faq->'items') i), '[]'))
      where jsonb_array_length(coalesce(bl.feat->'items', '[]')) > 0
    ) g
   where x.level = 3
  on conflict (scope, module_key, kind, key) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function core.generate_trade_templates_deep() from public, anon, authenticated;

-- Run the deep pass after the basic one, every time
do $$
declare src text;
begin
  select prosrc into src from pg_proc where oid = 'core.generate_trade_templates()'::regprocedure;
  if position('generate_trade_templates_deep' in src) = 0 then
    execute replace(pg_get_functiondef('core.generate_trade_templates()'::regprocedure),
      'get diagnostics v_n = row_count;' || chr(10) || '  return v_n;',
      'get diagnostics v_n = row_count;' || chr(10) || '  perform core.generate_trade_templates_deep();' || chr(10) || '  return v_n;');
  end if;
end $$;

select core.generate_trade_templates();

-- 1168c/d (applied 2026-11-22): also skip logs, histories, registers and enquiries for customer emails,
-- and plainer wording ("Here are the details of your ... with us").
do $$
declare src text := pg_get_functiondef('core.generate_trade_templates_deep()'::regprocedure);
begin
  src := replace(src, '|rota|shift)''', '|rota|shift|log$|log |history|register|regulat|inquir|enquir|documentation|record keeping)''');
  src := replace(src, $q$' from {company}'$q$, $q$' details from {company}'$q$);
  src := replace(src, $q$'Here is your ' || lower(sc->>'name') || ':'$q$, $q$'Here are the details of your ' || lower(sc->>'name') || ' with us:'$q$);
  src := replace(src, $q$'If anything looks wrong, just reply to this email.'$q$, $q$'If anything is not right, reply to this email and we will put it right.'$q$);
  execute src;
end $$;
select core.generate_trade_templates();
