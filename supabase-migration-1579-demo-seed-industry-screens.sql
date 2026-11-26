-- 1579: seed industry work screens of a TEST company.
-- demo_seed.ir_value(field, i) gives a realistic value for one screen field from its type and label.
-- demo_seed.ir_fill(tenant, user, per_screen, max_types) saves per_screen records in every screen
-- the company can see (commerce.ir_types) through commerce.ir_save as that member, so the same
-- checks as the app apply. Records are tracked in demo_seed.rows (demo_seed.clear removes them).

create or replace function demo_seed.ir_value(p_f jsonb, p_i int)
returns jsonb language plpgsql volatile set search_path to 'pg_catalog', 'demo_seed', 'public' as $fn$
declare
  t text := coalesce(p_f->>'type', 'text');
  l text := lower(coalesce(p_f->>'label', p_f->>'key', ''));
  first text[] := array['Aisha','Omar','Liam','Sofia','Yusuf','Mei','Carlos','Priya','Noah','Fatima','Ethan','Zara','Lucas','Amara','Hassan','Elena','Ravi','Chloe','Ibrahim','Nina'];
  last text[] := array['Khan','Smith','Garcia','Patel','Chen','Al Mansoori','Okafor','Rossi','Kim','Hughes','Nasser','Silva','Ahmed','Novak','Ito','Haddad','Brown','Mehta','Lopez','Wright'];
  cos text[] := array['Gulf Retail FZE','Blue Harbor Trading','Nimbus Foods','Atlas Logistics','Crescent Pharma','Summit Builders','Oasis Hospitality','Falcon Motors','Pearl Textiles','Zenith Electronics'];
  places text[] := array['Main warehouse','Site A - Bay 3','Dubai Marina branch','Jebel Ali yard','Head office, floor 2','Al Quoz workshop','Sharjah depot','Abu Dhabi clinic','Loading dock 4','Service area B'];
  r int := p_i + floor(random() * 1000)::int;
  opts jsonb := p_f->'options';
begin
  if t = 'check' then return to_jsonb(random() < 0.6); end if;
  if t = 'select' and jsonb_typeof(opts) = 'array' and jsonb_array_length(opts) > 0 then
    return opts->(r % jsonb_array_length(opts));
  end if;
  if t = 'date' then
    if l ~ '(expir|due|next|renew|until|end|valid to|review by|deadline|return)' then
      return to_jsonb((current_date + 10 + r % 120)::text);
    end if;
    return to_jsonb((current_date - r % 90)::text);
  end if;
  if t = 'datetime' then
    return to_jsonb(to_char(now() - make_interval(hours => r % 500), 'YYYY-MM-DD"T"HH24:MI'));
  end if;
  if t = 'number' then
    return to_jsonb(case
      when l ~ '(%|percent|pct|rate)' then round((2 + random() * 60)::numeric, 1)
      when l ~ '(minute)' then (5 + r % 115)::numeric
      when l ~ '(hour)' then round((0.5 + random() * 11)::numeric, 1)
      when l ~ '(day)' then (1 + r % 30)::numeric
      when l ~ '(temp|°c)' then round((2 + random() * 36)::numeric, 1)
      when l ~ '(depth|height|length|width|distance|metre| m\)|\(m\))' then round((1 + random() * 40)::numeric, 1)
      when l ~ '(km)' then (5 + r % 900)::numeric
      when l ~ '(kg|weight|tonne|ton)' then round((1 + random() * 900)::numeric, 1)
      when l ~ '(litre|liter|volume)' then round((1 + random() * 500)::numeric, 1)
      when l ~ '(score|rating|grade|level)' then (1 + r % 5)::numeric
      when l ~ '(age)' then (18 + r % 50)::numeric
      when l ~ '(year)' then (2018 + r % 9)::numeric
      when l ~ '(price|cost|fee|amount|value|charge|total|budget|deposit|aed|usd|paid|salary|rent)' then round((50 + random() * 9500)::numeric, 2)
      when l ~ '(count|qty|quantity|number of|people|guests|units|pieces|items|seats|staff)' then (1 + r % 60)::numeric
      else (1 + r % 250)::numeric end);
  end if;
  if t = 'longtext' then
    return to_jsonb((array[
      'Checked on site with the team lead. No issues found; next review booked.',
      'Customer reported the problem by phone. Root cause found and fixed the same day.',
      'Work completed as planned. Photos attached and signed off by the supervisor.',
      'Minor delay due to parts. Supplier confirmed delivery; follow-up scheduled.',
      'Agreed terms: monthly review, 48-hour response, quarterly report to management.',
      'Risk assessed as low after controls were applied. Staff briefed at the morning meeting.'])[1 + r % 6]);
  end if;
  -- text
  return to_jsonb(case
    when l ~ '(email)' then lower(first[1 + r % 20]) || '.' || lower(replace(last[1 + (r * 7) % 20], ' ', '')) || '@example.com'
    when l ~ '(phone|mobile|tel|whatsapp)' then demo_seed.safe_phone(r)
    when l ~ '(name|diver|person|staff|driver|technician|inspector|officer|manager|lead|by$|who|contact|patient|guest|client name|owner|supervisor|teacher|student|witness|signed|approver|assessor|engineer|worker|employee)'
      then first[1 + r % 20] || ' ' || last[1 + (r * 7) % 20]
    when l ~ '(company|supplier|vendor|customer|insurer|carrier|contractor|provider|lab|agency|partner|bank|client)' then cos[1 + r % 10]
    when l ~ '(location|site|address|area|place|branch|room|zone|bay|warehouse|depot|venue|destination|origin|from|to$)' then places[1 + r % 10]
    when l ~ '(plate|registration|reg no|vehicle)' then 'DXB ' || chr(65 + r % 26) || ' ' || (10000 + r % 89999)
    when l ~ '(ref|reference|number|no\.|id$| id|code|serial|batch|lot|invoice|order|ticket|policy|permit|licen|certificate|cert)' then upper(left(regexp_replace(l, '[^a-z]', '', 'g'), 3)) || '-' || (1000 + r % 9000)
    when l ~ '(account|ledger|gl )' then (array['Sales revenue','Trade receivables','Cost of sales','Accrued expenses','Prepaid rent','Bank - current account','VAT payable','Office supplies'])[1 + r % 8]
    when l ~ '(adjustment|entry|journal)' then (array['Year-end accrual','Stock write-down','Depreciation catch-up','Revenue cut-off','Bad debt provision','Prepayment release'])[1 + r % 6]
    when l ~ '(service|task|activity|procedure|treatment|job|work|course|session|class|test|check|inspection)' then (array['Full service','Safety inspection','Routine check','Deep clean','Annual review','Repair and replace','Calibration','Induction session'])[1 + r % 8]
    when l ~ '(subject|title|topic|purpose|objective|goal)' then (array['Quarterly review','Supplier onboarding','Site safety walk','Customer follow-up','Process improvement','Budget planning'])[1 + r % 6]
    when l ~ '(colour|color)' then (array['White','Black','Silver','Blue','Red','Green'])[1 + r % 6]
    when l ~ '(size)' then (array['S','M','L','XL','Standard','Large'])[1 + r % 6]
    when l ~ '(model|make|brand|equipment|device|machine|tool|asset|item|product|part)' then (array['Bosch GSR 18V','Caterpillar 320','Toyota Hilux','Dell Latitude 5440','Hikvision DS-2CD','Atlas Copco GA30','Philips IntelliVue','Honeywell XNX'])[1 + r % 8]
    when l ~ '(method|type|kind|category)' then (array['Standard','Visual check','Scheduled','Manual','Routine','Urgent'])[1 + r % 6]
    when l ~ '(result|outcome|finding|status)' then (array['Passed','Passed with notes','Needs follow-up','Completed','Accepted'])[1 + r % 5]
    when l ~ '(reason|cause|issue|problem|complaint)' then (array['Wear and tear','Late delivery','Customer request','Damaged on arrival','Scheduled maintenance'])[1 + r % 5]
    when l ~ '(note|comment|remark|detail|description)' then 'Logged during routine check, no further action needed.'
    else initcap(coalesce(p_f->>'label', 'Value')) || ' - ' || (array['Unit A','Unit B','Main','North wing','Phase 1','Phase 2','Line 3','Zone C','Standard','Primary'])[1 + r % 10] end);
end $fn$;

create or replace function demo_seed.ir_fill(p_tenant uuid, p_user uuid, p_per int default 3, p_from int default 1, p_to int default 100000)
returns jsonb language plpgsql set search_path to 'pg_catalog', 'demo_seed', 'public' as $fn$
declare
  types jsonb; t jsonb; f jsonb; d jsonb; k int; ok int := 0; bad int := 0; lasterr text;
  cust uuid; item uuid; rec jsonb; idx int := 0; have int;
begin
  if not exists (select 1 from public.tenants where id = p_tenant and name ~* '(test|qa|demo|e2e|northwind)') then
    raise exception 'ir_fill only runs on a test company';
  end if;
  if not exists (select 1 from public.tenant_members where tenant_id = p_tenant and user_id = p_user) then
    raise exception 'user is not a member of that company';
  end if;
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  types := commerce.ir_types(p_tenant);
  for t in select value from jsonb_array_elements(types) loop
    idx := idx + 1;
    continue when idx < p_from or idx > p_to;
    select count(*) into have from commerce.ir_records where tenant_id = p_tenant and type_code = t->>'code';
    for k in (have + 1)..p_per loop
      d := '{}'::jsonb;
      for f in select value from jsonb_array_elements(coalesce(t->'fields', '[]')) loop
        d := d || jsonb_build_object(f->>'key', demo_seed.ir_value(f, k * 37 + idx));
      end loop;
      cust := null; item := null;
      if t->>'link' = 'customer' then select id into cust from accounting.customers where tenant_id = p_tenant order by random() limit 1; end if;
      if t->>'link' = 'item' then select id into item from inventory.items where tenant_id = p_tenant order by random() limit 1; end if;
      begin
        rec := commerce.ir_save(p_tenant, null, t->>'code', cust, item, (t->>'name') || ' ' || k, d,
                                (array['open','done','open'])[1 + k % 3], case when k % 2 = 0 then current_date + 14 else null end);
        insert into demo_seed.rows (tenant_id, tbl, row_id) values (p_tenant, 'commerce.ir_records'::regclass, rec->>'id');
        ok := ok + 1;
      exception when others then bad := bad + 1; lasterr := sqlerrm;
      end;
    end loop;
  end loop;
  insert into demo_seed.log (tenant_id, tbl, ok, failed, last_error) values (p_tenant, 'commerce.ir_records', ok, bad, lasterr);
  return jsonb_build_object('screens', jsonb_array_length(types), 'saved', ok, 'failed', bad, 'last_error', lasterr);
end $fn$;

revoke all on function demo_seed.ir_value(jsonb, int) from public, anon, authenticated;
revoke all on function demo_seed.ir_fill(uuid, uuid, int, int, int) from public, anon, authenticated;
