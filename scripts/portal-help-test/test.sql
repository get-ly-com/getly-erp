\set QUIET on
-- ids: 1, 2 = companies, 1x = staff, 4x = customers, 5x = portal people
create function t.i(n int) returns uuid language sql immutable as $$ select ('00000000-0000-0000-0000-' || lpad(n::text, 12, '0'))::uuid $$;
create function t.me(n int) returns void language sql as $$ select set_config('t.uid', t.i(n)::text, false) $$;
create function t.ok(p_what text, p boolean) returns void language plpgsql as $$ begin if p is not true then raise exception 'FAIL %', p_what; end if; end $$;
create function t.no(p_what text, p_sql text, p_like text) returns void language plpgsql as $$ declare m text; begin
  begin execute p_sql; exception when others then m := sqlerrm; end;
  if m is null or m not like p_like then raise exception 'FAIL %: got %', p_what, coalesce(m, 'no refusal'); end if; end $$;
insert into public.tenants values (t.i(1), 'Acme'), (t.i(2), 'Other');
insert into public.tenant_members values (t.i(1), t.i(10), 'owner'), (t.i(1), t.i(11), 'member'), (t.i(2), t.i(14), 'owner');
insert into marketing.portal_settings (tenant_id) values (t.i(1)), (t.i(2));
insert into accounting.customers values (t.i(40), t.i(1), 'Bright Cafe'), (t.i(41), t.i(1), 'Rival Cafe'), (t.i(42), t.i(2), 'Elsewhere');
insert into marketing.portal_users values (t.i(50), 'ann', t.i(1), 'customer', t.i(40), 'Ann Lee', 'ann@x.test'), (t.i(51), 'bob', t.i(1), 'customer', t.i(41), 'Bob Roy', 'bob@x.test'),
  (t.i(52), 'sup', t.i(1), 'supplier', null, 'Sue', 'sue@x.test'), (t.i(53), 'far', t.i(2), 'customer', t.i(42), 'Far Away', 'far@x.test'), (t.i(54), 'solo', t.i(1), 'customer', null, 'Solo', 'solo@x.test');
create temp table k (name text primary key, id uuid); grant all on k to anon, authenticated;
grant all on all functions in schema t to anon, authenticated;

-- Articles -------------------------------------------------------------------------------------------------
set role authenticated; select t.me(10);
insert into k values ('returns', crm.cp_article_save(t.i(1), null, 'How to return goods', 'Send them back within 30 days. 100% refund.', 'Returns', true)),
  ('pay', crm.cp_article_save(t.i(1), null, 'Ways to pay', 'Card or bank transfer.', 'Billing', true)),
  ('draft', crm.cp_article_save(t.i(1), null, 'Secret draft', 'Not ready', 'Billing', false));
select t.me(14); insert into k values ('theirs', crm.cp_article_save(t.i(2), null, 'Their article', 'Theirs only', 'General', true));

set role anon;
select t.ok('published only, by topic', (select string_agg(x ->> 'title', '|') from jsonb_array_elements(marketing.portal_help('ann')) x) = 'Ways to pay|How to return goods');
select t.ok('every word, any order, any case', jsonb_array_length(marketing.portal_help('ann', ' REFUND  goods ')) = 1);
select t.ok('a percent sign is just a character', jsonb_array_length(marketing.portal_help('ann', '%')) = 1 and jsonb_array_length(marketing.portal_help('ann', '_')) = 0);
select t.ok('drafts are not found', marketing.portal_help('ann', 'secret') = '[]');
select t.ok('preview finds', jsonb_array_length(marketing.portal_help('ann-preview', 'pay')) = 1);
select t.no('draft by id', format('select marketing.portal_help_article(%L, %L)', 'ann', id), 'This article is no longer here') from k where name = 'draft';
select t.no('other company article', format('select marketing.portal_help_article(%L, %L)', 'ann', id), 'This article is no longer here') from k where name = 'theirs';
select t.no('vote on other company article', format('select marketing.portal_help_vote(%L, %L, true)', 'ann', id), 'This article is no longer here') from k where name = 'theirs';
select t.no('supplier', $$select marketing.portal_help('sup')$$, 'Not found');
select t.no('signed out', $$select marketing.portal_help('nope')$$, 'Please sign in%');
select t.ok('open', (marketing.portal_help_article('ann', id) ->> 'body') like 'Send them%' and marketing.portal_help_article('ann-preview', id) ->> 'my_vote' is null) from k where name = 'returns';
select marketing.portal_help_vote('ann', id, true), marketing.portal_help_vote('ann', id, true) from k where name = 'returns';
select marketing.portal_help_vote('bob', id, false) from k where name = 'returns';
select marketing.portal_help_vote('ann', id, false) from k where name = 'returns';
select t.no('preview vote', format('select marketing.portal_help_vote(%L, %L, true)', 'ann-preview', id), 'This is a preview%') from k where name = 'returns';
select t.ok('vote remembered', (marketing.portal_help_article('ann', id) ->> 'my_vote') = 'false') from k where name = 'returns';
select marketing.portal_visit('ann', 'phone'), marketing.portal_visit('ann', 'phone'), marketing.portal_visit('bob', 'made-up'), marketing.portal_visit('ann-preview', 'phone'), marketing.portal_visit('sup', 'phone');
reset role;
select t.ok('one vote each', (helpful, not_helpful) = (0, 2)) from crm.cp_articles where title like 'How%';
select t.ok('views without previews', views = 2) from crm.cp_articles where title like 'How%';
select t.ok('counted', (select string_agg(kind || n, ',' order by kind) from (select kind, count(*) n from crm.cp_events group by kind) x) = 'article_view2,search2,search_miss2,visit2');
select t.ok('device', (select string_agg(device, ',' order by device) from crm.cp_events where kind = 'visit') = 'desktop,phone');
insert into crm.cp_events (tenant_id, portal_user, kind) select t.i(1), t.i(54), 'search' from generate_series(1, 200);
set role anon; select t.ok('search still works past the daily count', jsonb_array_length(marketing.portal_help('solo', 'pay')) = 1); reset role;
select t.ok('but is not counted', (select count(*) from crm.cp_events where portal_user = t.i(54)) = 200);
delete from crm.cp_events where portal_user = t.i(54);

-- Questions ------------------------------------------------------------------------------------------------
set role anon;
select marketing.portal_question_ask('ann', '  My invoice 1042 looks wrong <b>why</b>? ');
select t.no('too short', $$select marketing.portal_question_ask('ann', '  Hi ')$$, 'Write your question%');
select t.no('preview', $$select marketing.portal_question_ask('ann-preview', 'Hello there')$$, 'This is a preview%');
select t.no('supplier asks', $$select marketing.portal_question_ask('sup', 'Hello there')$$, 'Not found');
select t.ok('ann sees hers', (j -> 'mine' -> 0 ->> 'question') = 'My invoice 1042 looks wrong <b>why</b>?' and (j -> 'mine' -> 0 ->> 'status') = 'open') from marketing.portal_questions('ann') j;
select t.ok('bob sees nothing', marketing.portal_questions('bob') = '{"mine": [], "shared": []}');
reset role;
insert into k select 'q', id from crm.cp_questions;
select t.ok('staff alert, owner only', (select string_agg(title || '>' || link || '>' || user_id, ',') from crm.notifications) = 'New question from Ann Lee (Bright Cafe)>/dashboard/portal/questions>' || t.i(10));
set role authenticated; select t.me(11);
select t.no('share before answering', format('select crm.cp_question_share(%L, %L, true)', t.i(1), id), 'Answer the question%') from k where name = 'q';
select crm.cp_answer(t.i(1), id, 'Sorry, we have fixed it.') from k where name = 'q';
reset role; select t.ok('email says no detail', count(*) = 1 and bool_and(address = 'ann@x.test' and subject = 'Acme has answered your question' and text_body not like '%fixed%' and html like '%portal?c=k%')) from marketing.sends;
set role anon;
select t.ok('ann reads it', (marketing.portal_questions('ann') -> 'mine' -> 0 -> 'answers' -> 0 ->> 'body') like 'Sorry%');
select t.ok('answered is still private', marketing.portal_questions('bob') -> 'shared' = '[]');
set role authenticated;
select crm.cp_question_share(t.i(1), id, true) from k where name = 'q';
select t.ok('staff list', (j -> 0 ->> 'shared') = 'true' and (j -> 0 ->> 'emails') = 'true') from crm.cp_questions_list(t.i(1)) j;
set role anon;
select t.ok('bob sees it, without a name', jsonb_array_length(j -> 'shared') = 1 and j::text not like '%Ann%' and j::text not like '%Bright%') from marketing.portal_questions('bob') j;
select t.ok('ann sees it once', jsonb_array_length(j -> 'shared') = 0 and (j -> 'mine' -> 0 ->> 'shared') = 'true') from marketing.portal_questions('ann') j;
select t.ok('other company sees nothing', marketing.portal_questions('far') = '{"mine": [], "shared": []}');
set role authenticated;
select crm.cp_question_status(t.i(1), id, 'hidden') from k where name = 'q';
set role anon;
select t.ok('hidden from bob', marketing.portal_questions('bob') -> 'shared' = '[]');
select t.ok('ann told it is closed, no answers', (marketing.portal_questions('ann') -> 'mine' -> 0 ->> 'status') = 'hidden' and marketing.portal_questions('ann') -> 'mine' -> 0 -> 'answers' = '[]');
set role authenticated;
select crm.cp_question_status(t.i(1), id, 'open') from k where name = 'q';
select t.ok('back as answered and private', (j -> 0 ->> 'status') = 'answered' and (j -> 0 ->> 'shared') = 'false') from crm.cp_questions_list(t.i(1)) j;
select t.me(14);
select t.no('other company shares', format('select crm.cp_question_share(%L, %L, true)', t.i(1), id), 'Not allowed') from k where name = 'q';
select t.no('other company, own id', format('select crm.cp_question_share(%L, %L, false)', t.i(2), id), 'Answer the question%') from k where name = 'q';
set role anon;
select marketing.portal_question_ask('bob', 'Question number ' || n) from generate_series(1, 10) n;
select t.no('ten a day', $$select marketing.portal_question_ask('bob', 'One more please')$$, 'You have asked 10%');

-- Feedback -------------------------------------------------------------------------------------------------
select marketing.portal_feedback_send('ann', 2, 'Delivery or visits', ' Late twice ');
select t.no('six stars', $$select marketing.portal_feedback_send('ann', 6, 'General', '')$$, 'Choose from 1%');
select t.no('no stars', $$select marketing.portal_feedback_send('ann', null, 'General', '')$$, 'Choose from 1%');
select t.no('made-up area', $$select marketing.portal_feedback_send('ann', 5, 'Hack', '')$$, 'Choose what%');
select t.no('preview feedback', $$select marketing.portal_feedback_send('ann-preview', 5, 'General', '')$$, 'This is a preview%');
select t.ok('own only', jsonb_array_length(marketing.portal_feedback('ann') -> 'mine') = 1 and marketing.portal_feedback('bob') -> 'mine' = '[]');
reset role; insert into k select 'f', id from crm.cp_feedback; delete from marketing.sends;
set role authenticated; select t.me(11);
select crm.cp_feedback_update(t.i(1), id, 'seen', null), crm.cp_feedback_update(t.i(1), id, 'acted', 'New driver now') from k where name = 'f';
select crm.cp_feedback_update(t.i(1), id, 'acted', 'New driver now') from k where name = 'f';
reset role; select t.ok('one email, for the reply only', count(*) = 1 and min(subject) = 'Acme has replied to your feedback') from marketing.sends;
set role anon;
select t.ok('reply shown', (marketing.portal_feedback('ann') -> 'mine' -> 0 ->> 'reply') = 'New driver now');
select marketing.portal_feedback_send('bob', 5, 'General', '') from generate_series(1, 5);
select t.no('five a day', $$select marketing.portal_feedback_send('bob', 5, 'General', '')$$, 'You have sent feedback 5%');

-- Menu, and what stays shut --------------------------------------------------------------------------------
set role authenticated; select t.me(10);
select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","menu":["Invoices","Help"]}');
set role anon;
select t.no('questions off', $$select marketing.portal_question_ask('ann', 'Hello there')$$, 'Not found');
select t.no('feedback off', $$select marketing.portal_feedback('ann')$$, 'Not found');
select t.ok('help still on', jsonb_array_length(marketing.portal_help('ann')) = 2);
set role authenticated;
select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","menu":["Questions","Feedback"]}');
select t.no('votes table', 'select * from crm.cp_article_votes', '%permission denied%');
set role anon;
select t.no('help off', $$select marketing.portal_help('ann')$$, 'Not found');
select t.no('anon ' || f, 'select ' || f, '%permission denied%') from unnest(array['crm.cp_count(null, null, null)', 'crm.cp_alert_staff(null, null, null, null, null)', 'marketing.portal_note(null, null, null, null)', 'marketing.portal_reach(null, null)',
  'crm.cp_answers_of(null)', 'marketing.portal_customer(null, null)', 'crm.cp_question_share(null, null, true)', 'crm.cp_questions_list(null)']) f;
reset role;
-- No email about a tab the customer can't open, or to someone who can't sign in
delete from marketing.sends;
set role authenticated;
select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","menu":["Invoices"]}');
select crm.cp_answer(t.i(1), id, 'More detail') from k where name = 'q';
select t.ok('screen says no email', not exists (select 1 from jsonb_array_elements(crm.cp_questions_list(t.i(1))) x where (x ->> 'emails')::boolean));
reset role; select t.ok('tab off, no email', not exists (select 1 from marketing.sends));
delete from crm.cp_settings; update marketing.portal_users set status = 'removed' where tok = 'ann';
select t.ok('removed person, no email', not marketing.portal_reach(t.i(50), 'Questions') and marketing.portal_reach(t.i(51), 'Questions'));
set role authenticated; select crm.cp_settings_save(t.i(1), '{"brand_color":"#aa0000","menu":["Invoices","Questions"]}');
select t.no('who searched is hidden from staff', 'select portal_user from crm.cp_events', '%permission denied%');
select t.ok('the rest of it is not', has_column_privilege('crm.cp_events', 'kind', 'select') and has_column_privilege('crm.cp_events', 'at', 'select') and not has_column_privilege('crm.cp_events', 'portal_user', 'select'));
reset role;
-- A person with no name can still ask; blank lines are not a question
update marketing.portal_users set name = null where tok = 'solo'; delete from crm.cp_settings;
set role anon; select marketing.portal_question_ask('solo', E'\n Can I pay later? \n');
select t.no('only blank lines', $$select marketing.portal_question_ask('solo', E'\n\n\n\n\n\n')$$, 'Write your question%');
reset role; select t.ok('email stands in for the name', exists (select 1 from crm.cp_questions where asked_by = 'solo@x.test' and question = 'Can I pay later?'));
delete from crm.cp_questions where asked_by = 'solo@x.test';
insert into crm.cp_settings (tenant_id, menu) values (t.i(1), array['Invoices', 'Questions']);
delete from marketing.portal_users where tok = 'ann';
select t.ok('removing a person keeps their question', exists (select 1 from crm.cp_questions q join k on k.id = q.id and k.name = 'q' where q.portal_user is null));
select 'all checks passed';
