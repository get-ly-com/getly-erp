-- Test for 9260 to 9262. One transaction, rolled back. Needs a database that already has the three migrations:
--   (echo 'begin;'; cat supabase/tests/9260_9262_property_test.sql; echo 'rollback;') | psql -q -v ON_ERROR_STOP=1 <test database>
create or replace function pg_temp.act_as(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claims', case when p is null then '' else json_build_object('sub', p, 'role', 'authenticated', 'aal', 'aal2')::text end, true); end $$;
create or replace function pg_temp.refused(p_sql text, p_like text) returns void language plpgsql as $$
begin
  begin execute p_sql; exception when others then assert sqlerrm like p_like, format('expected %s, got %s', p_like, sqlerrm); return; end;
  assert false, 'should be refused: ' || p_sql;
end $$;

do $$
declare t uuid := gen_random_uuid(); t2 uuid := gen_random_uuid(); boss uuid := gen_random_uuid(); agent uuid := gen_random_uuid(); viewer uuid := gen_random_uuid(); outsider uuid := gen_random_uuid();
  seller uuid; buyer uuid; buyer2 uuid; alien uuid; l1 uuid; l2 uuid; l3 uuid; r jsonb; v uuid; o1 uuid; o2 uuid; d uuid; link text; base jsonb; s record; prop uuid; unit uuid; lease uuid; bank uuid; inv uuid; x numeric; pid uuid; cid uuid; n int;
begin
  insert into auth.users (id, email, raw_user_meta_data) values (boss, 'boss@test.dev', '{"full_name":"Bo Ss"}'), (agent, 'agent@test.dev', '{"full_name":"Ag Ent"}'), (viewer, 'viewer@test.dev', '{}'), (outsider, 'out@test.dev', '{}');
  insert into public.tenants (id, name) values (t, 'Test Homes'), (t2, 'Other Homes');
  insert into public.tenant_members (tenant_id, user_id, role) values (t, boss, 'owner'), (t, agent, 'accountant'), (t, viewer, 'viewer'), (t2, outsider, 'owner') on conflict do nothing;
  insert into crm.contacts (tenant_id, name, email, phone) values (t, 'Sel Ler', 'seller@x.dev', '1') returning id into seller;
  insert into crm.contacts (tenant_id, name, email) values (t, 'Buy Er', 'buyer@x.dev') returning id into buyer;
  insert into crm.contacts (tenant_id, name, email) values (t, 'Buy Two', 'two@x.dev') returning id into buyer2;
  insert into crm.contacts (tenant_id, name) values (t2, 'Alien') returning id into alien;

  -- Listings: drafts, readiness, permissions
  perform pg_temp.act_as(agent);
  base := jsonb_build_object('title', 'Palm Villa', 'kind', 'sale', 'property_type', 'villa', 'price', '10000000', 'bedrooms', '6', 'area_sqm', '900', 'area', 'Palm Jumeirah', 'city', 'Dubai', 'address', 'SECRET STREET 9', 'private_note', 'SECRET NOTE', 'owner_contact_id', seller, 'commission_percent', '2', 'features', jsonb_build_array('Private beach', 'Pool'));
  l1 := crm.save_property_listing(t, null, base);
  assert (select status = 'draft' and number = 1001 and agent_id = agent from crm.property_listings where id = l1), 'new listing is a draft, numbered, with its agent';
  perform pg_temp.refused(format('select crm.set_property_listing_status(%L, %L, ''available'')', t, l1), 'Not ready for the market%description%photo%');
  base := base || '{"description":"Beachfront villa.","photos":["https://x.dev/1.jpg","https://x.dev/2.jpg"]}';
  perform crm.save_property_listing(t, l1, base);
  perform crm.set_property_listing_status(t, l1, 'available');
  perform pg_temp.refused(format('select crm.save_property_listing(%L, %L, %L)', t, l1, base || '{"photos":[]}'), 'This listing is on the market%');
  perform pg_temp.refused(format('select crm.set_property_listing_status(%L, %L, ''closed'')', t, l1), 'Choose draft%');
  perform pg_temp.refused(format('select crm.save_property_listing(%L, null, %L)', t, base || jsonb_build_object('owner_contact_id', alien)), 'Choose the owner%');
  perform pg_temp.refused(format('select crm.save_property_listing(%L, null, %L)', t, base || jsonb_build_object('agent_id', outsider)), 'Choose an agent%');
  perform pg_temp.refused(format('select crm.save_property_listing(%L, null, %L)', t, base || '{"photos":["javascript:alert(1)"]}'), 'Photo links%');
  perform crm.save_property_listing(t, l1, base || '{"price":"9500000"}');
  assert (select count(*) = 1 from crm.property_price_changes where listing_id = l1 and old_price = 10000000), 'price change written down';
  l2 := crm.save_property_listing(t, null, base || '{"title":"Quiet Penthouse","is_private":"true","property_type":"penthouse","bedrooms":"4"}');
  perform crm.set_property_listing_status(t, l2, 'available');
  l3 := crm.save_property_listing(t, null, base || '{"title":"Unused"}');
  perform pg_temp.refused(format('select crm.delete_property_listing(%L, %L)', t, l3), 'Only owners%');
  perform pg_temp.act_as(viewer);
  assert jsonb_array_length(crm.property_listings_overview(t)->'listings') = 3, 'a viewer can look';
  perform pg_temp.refused(format('select crm.save_property_listing(%L, %L, %L)', t, l1, base), 'Your role can only view%');
  perform pg_temp.act_as(outsider);
  for s in select unnest(array[format('select crm.property_overview(%L)', t), format('select crm.get_property_listing(%L, %L)', t, l1), format('select crm.save_property_listing(%L, %L, %L)', t, l1, base), format('select crm.property_buyers_overview(%L)', t),
    format('select crm.property_viewings_overview(%L)', t), format('select crm.property_deals_overview(%L)', t), format('select crm.property_collections_overview(%L)', t), format('select crm.get_property_site(%L)', t), format('select accounting.property_owners_overview(%L)', t)]) q loop
    perform pg_temp.refused(s.q, 'Not found'); end loop;
  perform pg_temp.refused(format('select crm.get_property_listing(%L, %L)', t2, l1), 'Listing not found');
  perform pg_temp.act_as(boss);
  perform crm.delete_property_listing(t, l3);
  perform pg_temp.refused(format('select crm.delete_property_listing(%L, %L)', t, l1), 'Only an unused draft%');

  -- Prices kept private can't be worked out from the order
  perform crm.save_property_site(t, '{"slug":"order-homes","enabled":"true","email":"a@b.dev"}');
  l3 := crm.save_property_listing(t, null, base || '{"title":"Hidden price","price":"99000000","price_on_request":"true"}'); perform crm.set_property_listing_status(t, l3, 'available');
  r := public.property_site_home('order-homes');
  update crm.property_listings set price = 1 where id = l3;
  assert (r->'listings')::text = (public.property_site_home('order-homes')->'listings')::text, 'the order does not give a hidden price away';
  delete from crm.property_listings where id = l3; delete from crm.property_sites where tenant_id = t;

  -- "Nobody yet" is a real answer, leaving the agent out means "me", and someone who left does not block the record
  l3 := crm.save_property_listing(t, null, base || '{"title":"No agent","agent_id":""}');
  assert (select agent_id is null from crm.property_listings where id = l3), 'nobody yet';
  insert into auth.users (id, email) values ('00000000-0000-4000-8000-00000000dead', 'left@test.dev');
  update crm.property_listings set agent_id = '00000000-0000-4000-8000-00000000dead' where id = l3;
  perform crm.save_property_listing(t, l3, base || '{"title":"No agent","agent_id":"00000000-0000-4000-8000-00000000dead"}');
  pid := crm.save_property_buyer(t, null, jsonb_build_object('contact_id', buyer, 'agent_id', ''));
  assert (select agent_id is null from crm.property_requirements where id = pid), 'nobody yet, buyer';
  update crm.property_requirements set agent_id = '00000000-0000-4000-8000-00000000dead' where id = pid;
  perform crm.save_property_buyer(t, pid, jsonb_build_object('contact_id', buyer, 'agent_id', '00000000-0000-4000-8000-00000000dead'));
  perform pg_temp.refused(format('select crm.save_property_buyer(%L, null, %L)', t, jsonb_build_object('contact_id', buyer, 'agent_id', '00000000-0000-4000-8000-00000000dead')), 'Choose an agent%');
  delete from crm.property_requirements where id = pid; delete from crm.property_listings where id = l3;

  -- Matching
  perform pg_temp.act_as(agent);
  perform crm.save_property_buyer(t, null, jsonb_build_object('contact_id', buyer, 'kind', 'sale', 'max_price', '10000000', 'min_bedrooms', '5', 'places', jsonb_build_array('palm'), 'types', jsonb_build_array('villa'), 'must_haves', jsonb_build_array('beach')));
  perform crm.save_property_buyer(t, null, jsonb_build_object('contact_id', buyer2, 'kind', 'sale', 'max_price', '1000000'));
  r := crm.get_property_listing(t, l1);
  assert jsonb_array_length(r->'matches') = 1 and (r->'matches'->0->>'score')::int = 100, 'the right buyer matches fully, the poor one not at all: ' || (r->'matches')::text;
  assert (crm.property_buyers_overview(t)->'buyers')::text like '%Quiet Penthouse%', 'off-market homes are matched for the team';
  perform pg_temp.refused(format('select crm.save_property_buyer(%L, null, %L)', t, jsonb_build_object('contact_id', buyer, 'min_price', '9', 'max_price', '1')), 'The lowest price%');

  -- Viewings
  v := crm.save_property_viewing(t, null, jsonb_build_object('listing_id', l1, 'contact_id', buyer, 'starts_at', now() + interval '1 day', 'minutes', '60'));
  perform pg_temp.refused(format('select crm.save_property_viewing(%L, null, %L)', t, jsonb_build_object('listing_id', l2, 'contact_id', buyer2, 'starts_at', now() + interval '1 day 30 minutes')), '%already has a viewing then%');
  perform pg_temp.refused(format('select crm.save_property_viewing(%L, null, %L)', t, jsonb_build_object('listing_id', l1, 'contact_id', buyer2, 'agent_id', boss, 'starts_at', now() + interval '1 day 30 minutes')), 'Someone else is viewing%');
  perform crm.save_property_viewing(t, null, jsonb_build_object('listing_id', l2, 'contact_id', buyer2, 'starts_at', now() + interval '1 day 1 hour'));
  perform pg_temp.refused(format('select crm.record_property_viewing(%L, %L, ''done'', 5)', t, v), 'This viewing has not happened%');
  update crm.property_viewings set starts_at = now() - interval '3 hours' where id = v;
  assert (crm.property_overview(t)->'attention'->>'feedback')::int = 1, 'asks for feedback';
  perform crm.record_property_viewing(t, v, 'done', 5, 'Loved it');

  -- Website
  perform pg_temp.refused(format('select crm.save_property_site(%L, ''{"slug":"test-homes","enabled":"true","email":"a@b.dev"}'')', t), 'Only owners%');
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select crm.save_property_site(%L, ''{"slug":"private"}'')', t), 'The web address%');
  perform crm.save_property_site(t, '{"slug":"test-homes","email":"a@b.dev"}');
  perform pg_temp.act_as(null);
  perform pg_temp.refused('select public.property_site_home(''test-homes'')', 'This page%');
  perform pg_temp.act_as(boss); perform crm.save_property_site(t, '{"slug":"test-homes","enabled":"true","email":"a@b.dev"}');
  perform pg_temp.act_as(outsider); perform pg_temp.refused(format('select crm.save_property_site(%L, ''{"slug":"test-homes"}'')', t2), 'That web address is taken%');
  perform pg_temp.act_as(null);
  -- A visitor signed in to another company still sees this company's own currency
  insert into accounting.settings (tenant_id, base_currency) values (t, 'AED') on conflict (tenant_id) do update set base_currency = 'AED';
  perform pg_temp.act_as(outsider);
  assert public.property_site_home('test-homes')->'company'->>'currency' = 'AED', 'visitors see the company''s own currency';
  perform pg_temp.act_as(null);
  r := public.property_site_home('Test-Homes');
  assert jsonb_array_length(r->'listings') = 1, 'only the public listing shows';
  r := public.property_site_listing('test-homes', 1001);
  assert r::text not like '%SECRET%' and r::text not like '%Sel Ler%' and r::text not like '%Quiet Penthouse%', 'nothing private leaks';
  assert (select sum(views) = 1 from crm.property_views where listing_id = l1), 'view counted';
  perform pg_temp.refused('select public.property_site_listing(''test-homes'', 1002)', 'This property is no longer%');
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Web Person","email":"web@x.dev","message":"Hi","wants_viewing":"true"}');
  assert (select count(*) = 1 from crm.leads where tenant_id = t and email = 'web@x.dev' and from_form and owner_id = agent), 'enquiry is a lead for the agent';
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Web Person","email":"WEB@x.dev","message":"Again"}');
  assert (select count(*) = 1 from crm.contacts where tenant_id = t and email = 'web@x.dev') and (select count(*) = 2 from crm.property_enquiries where tenant_id = t), 'same person is not added twice';
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Web Person","email":"web@x.dev","phone":"+971 50 1"}');
  assert (select phone is null from crm.contacts where tenant_id = t and email = 'web@x.dev') and exists (select 1 from crm.property_enquiries where tenant_id = t and phone = '+971 50 1'), 'a number typed later is kept with the enquiry, not written over the contact';
  perform pg_temp.act_as(boss); assert (crm.property_overview(t)->'enquiries')::text like '%+971 50 1%', 'and the team sees it'; perform pg_temp.act_as(null);
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Bot","email":"bot@x.dev","website":"spam"}');
  assert not exists (select 1 from crm.contacts where email = 'bot@x.dev'), 'robots are dropped';
  perform pg_temp.refused('select public.property_site_enquire(''test-homes'', 1001, ''{"name":"No way to reply"}'')', 'Enter an email or phone%');
  for n in 1..5 loop perform public.property_site_enquire('test-homes', 1001, '{"name":"Web Person","email":"web@x.dev"}'); end loop;
  perform pg_temp.refused('select public.property_site_enquire(''test-homes'', 1001, ''{"name":"Web Person","email":"web@x.dev"}'')', 'We already have%');
  perform set_config('request.headers', '{"x-forwarded-for":"192.0.2.9"}', true);
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Phone Person","phone":"+971 55 123 4567"}');
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Phone Person","phone":"00971551234567"}');
  assert (select count(*) = 1 from crm.contacts where tenant_id = t and name = 'Phone Person'), 'the same number typed differently is one person';
  for n in 1..10 loop perform public.property_site_enquire('test-homes', 1001, jsonb_build_object('name', 'Flood', 'email', 'f' || n || '@x.dev')); end loop;
  perform pg_temp.refused('select public.property_site_enquire(''test-homes'', 1001, ''{"name":"Flood","email":"f99@x.dev"}'')', 'We already have%');
  perform set_config('request.headers', '{"x-forwarded-for":"192.0.2.10"}', true);
  perform public.property_site_enquire('test-homes', 1001, '{"name":"Flood","email":"other@x.dev"}');
  assert not exists (select 1 from crm.property_enquiries where visitor_hash like '%192.0.2%'), 'the address itself is never kept';
  delete from crm.leads where tenant_id = t and name in ('Flood', 'Phone Person'); delete from crm.contacts where tenant_id = t and name in ('Flood', 'Phone Person');
  update crm.property_listings set permit_ends = current_date - 1 where id = l1;
  assert jsonb_array_length(public.property_site_home('test-homes')->'listings') = 0, 'a lapsed permit takes the listing off the website';
  update crm.property_listings set permit_ends = null where id = l1;

  -- Private collection
  perform pg_temp.act_as(agent);
  r := crm.create_property_collection(t, jsonb_build_object('contact_id', buyer, 'listings', jsonb_build_array(l2, l1), 'days', '7'));
  link := r->>'link'; cid := (r->>'id')::uuid;
  assert not exists (select 1 from crm.property_collections where link_hash = link), 'the link itself is not stored';
  perform pg_temp.act_as(null);
  r := public.property_private_open(link);
  assert r->'homes'->0->>'title' = 'Quiet Penthouse' and jsonb_array_length(r->'homes') = 2 and r::text not like '%SECRET%' and r::text not like '%Sel Ler%', 'client sees chosen homes in order, nothing private';
  perform public.property_private_answer(link, l2, 'no'); perform public.property_private_answer(link, l2, 'yes', 'Tuesday?'); perform public.property_private_answer(link, l2, 'no'); perform public.property_private_answer(link, l2, 'yes');
  assert (select count(*) = 1 from crm.activities where tenant_id = t and kind = 'task' and contact_id = buyer), 'one task, even when the first answer was no';
  perform pg_temp.refused(format('select public.property_private_answer(%L, %L, ''yes'')', link, gen_random_uuid()), 'That home%');
  perform pg_temp.refused(format('select public.property_private_open(%L)', repeat('a', 48)), 'This link has run out%');
  perform pg_temp.act_as(agent); perform crm.stop_property_collection(t, cid);
  perform pg_temp.act_as(null); perform pg_temp.refused(format('select public.property_private_open(%L)', link), 'This link has run out%');

  -- Offers and deals
  perform pg_temp.act_as(agent);
  perform pg_temp.refused(format('select crm.add_property_offer(%L, %L)', t, jsonb_build_object('listing_id', l1, 'contact_id', seller, 'amount', '1')), 'The owner can’t%');
  o1 := crm.add_property_offer(t, jsonb_build_object('listing_id', l1, 'contact_id', buyer, 'amount', '9000000', 'finance', 'mortgage'));
  o2 := crm.add_property_offer(t, jsonb_build_object('listing_id', l1, 'contact_id', buyer2, 'amount', '8000000'));
  update crm.property_offers set good_until = current_date - 3 where id = o1;
  perform pg_temp.refused(format('select crm.answer_property_offer(%L, %L, ''accept'')', t, o1), 'This offer ran out%');
  perform crm.answer_property_offer(t, o1, 'raise', 9100000, null, current_date + 5);
  assert (select good_until = current_date + 5 from crm.property_offers where id = o1), 'a renewed offer has a new date';
  perform crm.answer_property_offer(t, o1, 'counter', 9400000);
  d := (crm.answer_property_offer(t, o1, 'accept')->>'deal_id')::uuid;
  assert (select price = 9400000 and commission = 188000 from crm.property_deals where id = d), 'agreed at the last figure on the table, 2% commission';
  assert (select status = 'under_offer' from crm.property_listings where id = l1), 'under offer';
  assert exists (select 1 from crm.property_deal_steps where deal_id = d and name = 'Mortgage approved' and required), 'mortgage step added';
  perform pg_temp.refused(format('select crm.answer_property_offer(%L, %L, ''accept'')', t, o2), 'Another offer%');
  perform pg_temp.refused(format('select crm.answer_property_offer(%L, %L, ''decline'')', t, o1), 'This offer is already accepted');
  perform pg_temp.refused(format('select crm.complete_property_deal(%L, %L, current_date)', t, d), 'Only owners%');
  perform pg_temp.act_as(boss);
  perform pg_temp.refused(format('select crm.complete_property_deal(%L, %L, current_date)', t, d), 'Still to do%ID checked%');
  perform pg_temp.refused(format('select crm.save_property_deal(%L, %L, %L)', t, d, '{"commission":"188000","shares":[{"person":"A","percent":60},{"person":"B","percent":50}]}'), 'The shares add up%');
  perform crm.save_property_deal(t, d, jsonb_build_object('commission', '188000', 'shares', jsonb_build_array(jsonb_build_object('person', 'Ag Ent', 'user_id', agent, 'percent', 50))));
  select id into v from crm.property_deal_steps where deal_id = d limit 1;
  perform crm.set_property_deal_step(t, v, false, current_date); perform crm.set_property_deal_step(t, v, false, null);
  assert (select due_on is null from crm.property_deal_steps where id = v), 'a due date can be cleared';
  for s in select id from crm.property_deal_steps where deal_id = d and required loop perform crm.set_property_deal_step(t, s.id, true); end loop;
  r := crm.complete_property_deal(t, d, current_date, true);
  assert (select i.amount = 188000 and i.status = 'draft' from accounting.invoices i where i.id = (r->>'invoice_id')::uuid), 'commission invoice is a draft for the right amount';
  assert (select status = 'closed' from crm.property_listings where id = l1) and (select status = 'declined' from crm.property_offers where id = o2), 'sold, other offers closed';
  r := crm.get_property_deal(t, d);
  assert (r->'shares'->0->>'amount')::numeric = 94000, 'agent share';
  perform crm.mark_property_share_paid(t, (r->'shares'->0->>'id')::uuid, current_date);
  perform pg_temp.refused(format('select crm.mark_property_share_paid(%L, %L, current_date)', t, r->'shares'->0->>'id'), 'Complete the deal%');
  perform pg_temp.refused(format('select crm.save_property_deal(%L, %L, ''{"commission":"1"}'')', t, d), 'The commission is already%');
  -- A form opened before the share was paid sends it back as unpaid
  perform crm.save_property_deal(t, d, jsonb_build_object('commission', '188000', 'shares', (select jsonb_agg(e.j - 'paid_on') from jsonb_array_elements(r->'shares') e(j))));
  assert (select count(*) = 1 from crm.property_deal_shares where deal_id = d), 'a paid share is not added again by an old form';
  perform pg_temp.refused(format('select crm.cancel_property_deal(%L, %L, ''x'')', t, d), 'This deal is already%');
  -- A deal that falls through puts the home back
  o1 := crm.add_property_offer(t, jsonb_build_object('listing_id', l2, 'contact_id', buyer, 'amount', '5000000'));
  d := (crm.answer_property_offer(t, o1, 'accept', 5100000)->>'deal_id')::uuid;
  perform crm.cancel_property_deal(t, d, 'Finance refused');
  assert (select status = 'available' from crm.property_listings where id = l2), 'back on the market';

  -- Owners' money
  prop := accounting.save_rental_property(t, null, '{"name":"Marina House","kind":"rental"}');
  unit := accounting.save_rental_unit(t, null, jsonb_build_object('property_id', prop, 'name', '1'));
  lease := accounting.create_rental_lease(t, jsonb_build_object('unit_id', unit, 'contact_id', buyer2, 'rent', '1000', 'start_date', current_date - 40));
  select id into bank from accounting.accounts where tenant_id = t and is_cash and is_active order by code limit 1;
  perform accounting.run_rent_invoices(t, current_date);
  perform accounting.save_property_owner(t, prop, jsonb_build_object('owner_contact_id', seller, 'fee_percent', '10', 'keep_back', '100', 'starts_on', current_date - 40));
  select invoice_id into inv from accounting.rental_rent_invoices where lease_id = lease limit 1;
  r := accounting.property_owners_overview(t);
  assert (r->'properties'->0->>'balance')::numeric = 0, 'billed rent is not owed to the owner until it is received';
  insert into accounting.payments (tenant_id, invoice_id, account_id, payment_date, amount) values (t, inv, bank, current_date, 1000);
  perform accounting.add_property_owner_cost(t, prop, current_date, 'Plumber', 150);
  r := accounting.property_owners_overview(t);
  assert (r->'properties'->0->>'balance')::numeric = 750 and (r->'properties'->0->>'to_pay')::numeric = 650, '1000 - 100 fee - 150 cost, 100 kept back: ' || (r->'properties')::text;
  perform pg_temp.refused(format('select accounting.pay_property_owner(%L, %L, 651, current_date, %L)', t, prop, bank), 'Only 650%');
  perform pg_temp.refused(format('select accounting.pay_property_owner(%L, %L, 650, current_date - 5, %L)', t, prop, bank), 'Only 0%on that date'); -- the rent only came in today
  pid := accounting.pay_property_owner(t, prop, 650, current_date, bank, 'March');
  select sum(l.debit - l.credit) into x from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id where a.tenant_id = t and a.code = '5250';
  assert x = 650, 'posted to the books';
  r := accounting.get_property_owner_statement(t, prop, current_date - 30, current_date);
  assert (r->'totals'->>'closing')::numeric = 100 and (r->'totals'->>'fee')::numeric = 100 and jsonb_array_length(r->'lines') = 4, 'statement adds up: ' || r::text;
  perform pg_temp.refused(format('select accounting.save_property_owner(%L, %L, %L)', t, prop, jsonb_build_object('owner_contact_id', buyer, 'fee_percent', '10', 'starts_on', current_date - 40)), 'The owner has already been paid%');
  perform pg_temp.refused(format('select accounting.save_property_owner(%L, %L, %L)', t, prop, jsonb_build_object('owner_contact_id', seller, 'fee_percent', '5', 'starts_on', current_date - 40, 'fee_from', current_date)), 'The owner was paid on%');
  perform accounting.save_property_owner(t, prop, jsonb_build_object('owner_contact_id', seller, 'fee_percent', '5', 'keep_back', '100', 'starts_on', current_date - 40));
  assert (select sum(-amount) = 100 from accounting.property_owner_lines(prop) where kind = 'fee'), 'a new fee leaves rent already received alone';
  insert into accounting.payments (tenant_id, invoice_id, account_id, payment_date, amount) values (t, inv, bank, current_date + 1, 100);
  assert (select sum(-amount) = 105 from accounting.property_owner_lines(prop) where kind = 'fee'), 'and applies to rent received after it';
  delete from accounting.payments where tenant_id = t and invoice_id = inv and amount = 100;
  perform accounting.add_property_owner_cost(t, prop, current_date + 1, 'Dated today, east of here', 1);
  delete from accounting.property_owner_costs where property_id = prop and amount = 1;
  perform accounting.reverse_property_owner_payout(t, pid);
  perform pg_temp.refused(format('select accounting.reverse_property_owner_payout(%L, %L)', t, pid), 'Payout not found%');
  select coalesce(sum(l.debit - l.credit), 0) into x from accounting.journal_lines l join accounting.accounts a on a.id = l.account_id where a.tenant_id = t and a.code = '5250';
  assert x = 0 and (accounting.property_owners_overview(t)->'properties'->0->>'balance')::numeric = 750, 'undo puts it all back';
  perform accounting.review_rental_lease(t, lease, 1200, current_date + 365, 'Yearly');
  assert (select rent = 1200 from accounting.rental_leases where id = lease) and (select old_rent = 1000 from accounting.rental_rent_reviews where lease_id = lease), 'rent review kept on record';
  perform pg_temp.act_as(agent);
  perform pg_temp.refused(format('select accounting.pay_property_owner(%L, %L, 1, current_date, %L)', t, prop, bank), 'Only owners%');

  -- Someone who may see only their own contacts
  insert into access.roles (id, tenant_id, name) values ('00000000-0000-4000-8000-00000000abcd', t, 'Own only');
  insert into access.role_permissions (role_id, perm_key, effect, scope) values ('00000000-0000-4000-8000-00000000abcd', 'crm.*', 'allow', 'own');
  insert into access.member_roles (tenant_id, user_id, role_id) values (t, agent, '00000000-0000-4000-8000-00000000abcd');
  update crm.contacts set owner_id = boss where tenant_id = t; update crm.contacts set owner_id = agent where id = buyer2;
  assert crm.property_scope(t) = array[agent], 'the rule is read: ' || coalesce(crm.property_scope(t)::text, 'null');
  update crm.property_viewings set note = 'Call Buy Er' where tenant_id = t and contact_id = buyer;
  update crm.property_offers set conditions = 'Buy Er pays cash', history = history || '[{"what":"counter","note":"Buy Er rang"}]' where tenant_id = t and contact_id = buyer;
  assert exists (select 1 from crm.property_viewings where note = 'Call Buy Er') and exists (select 1 from crm.property_offers where conditions = 'Buy Er pays cash'), 'there is something to hide';
  perform pg_temp.refused(format('select crm.set_property_enquiry_handled(%L, %L)', t, (select e.id from crm.property_enquiries e join crm.contacts c on c.id = e.contact_id where e.tenant_id = t and c.owner_id = boss limit 1)), 'Enquiry not found');
  for s in select unnest(array[format('crm.property_overview(%L)', t), format('crm.property_listings_overview(%L)', t), format('crm.get_property_listing(%L, %L)', t, l1), format('crm.get_property_listing(%L, %L)', t, l2), format('crm.property_buyers_overview(%L)', t),
    format('crm.property_viewings_overview(%L)', t), format('crm.property_deals_overview(%L)', t), format('crm.get_property_deal(%L, %L)', t, d), format('crm.property_collections_overview(%L)', t)]) q loop
    execute 'select ' || s.q into r;
    assert r::text !~ 'Sel Ler|Buy Er|Web Person|web@x|971 50 1', s.q || ' shows a colleague''s contact: ' || substring(r::text from '.{60}(?:Sel Ler|Buy Er|Web Person|web@x|971 50 1).{20}'); end loop;
  assert crm.property_buyers_overview(t)::text like '%Buy Two%' and crm.property_viewings_overview(t)::text like '%Buy Two%', 'their own still show';
  perform pg_temp.refused(format('select crm.save_property_buyer(%L, null, %L)', t, jsonb_build_object('contact_id', buyer)), 'Choose the person%');
  perform pg_temp.refused(format('select crm.stop_property_collection(%L, %L)', t, cid), 'Collection not found');
  perform crm.save_property_listing(t, l2, base || '{"title":"Quiet Penthouse","is_private":"true"}'); -- the owner is a colleague's contact and stays

  -- Merging two contacts keeps everything
  perform pg_temp.act_as(boss);
  select count(*) into n from crm.property_viewings where tenant_id = t;
  perform crm.merge_contacts(t, buyer2, buyer);
  assert (select count(*) = n from crm.property_viewings where tenant_id = t) and (select count(*) = 0 from crm.property_offers where contact_id = buyer)
    and exists (select 1 from crm.property_collections where contact_id = buyer2) and (select count(*) = 2 from crm.property_requirements where contact_id = buyer2) and exists (select 1 from crm.property_deals where buyer_contact_id = buyer2), 'merge moves property records';
  insert into crm.contacts (tenant_id, name) values (t, 'Seller again') returning id into v;
  perform crm.merge_contacts(t, v, seller);
  assert (select owner_contact_id = v from accounting.property_management where property_id = prop) and (select owner_contact_id = v from crm.property_listings where id = l1)
    and not exists (select 1 from accounting.property_owner_payouts where owner_contact_id = seller), 'merge moves the owner';
end $$;

-- Nobody reaches the tables or the inner helpers directly, and visitors only the five public functions
do $$
declare v text[];
begin
  select array_agg(p.proname order by p.proname) into v from pg_proc p where p.pronamespace in ('crm'::regnamespace, 'accounting'::regnamespace, 'public'::regnamespace) and p.proname ~ 'propert|review_rental' and has_function_privilege('anon', p.oid, 'execute');
  assert v = array['property_private_answer', 'property_private_open', 'property_site_enquire', 'property_site_home', 'property_site_listing'], 'open to visitors: ' || v::text;
  assert not exists (select 1 from pg_class c where c.relnamespace in ('crm'::regnamespace, 'accounting'::regnamespace) and c.relkind = 'r' and c.relname ~ '^property_' and (not c.relrowsecurity or has_table_privilege('authenticated', c.oid, 'select') or has_table_privilege('anon', c.oid, 'select'))), 'a table is open';
  assert not exists (select 1 from pg_proc p where p.proname in ('property_card', 'property_missing', 'property_shown', 'property_owner_lines', 'property_payout_account', 'property_person', 'property_scope', 'property_named', 'property_move_contact') and has_function_privilege('authenticated', p.oid, 'execute')), 'a helper is open';
  assert not has_schema_privilege('anon', 'crm', 'usage'), 'visitors must not reach the crm schema: the five public functions live in public';
end $$;
select 'all property checks passed' as result;
