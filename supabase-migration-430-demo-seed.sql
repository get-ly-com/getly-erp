-- 430: Demo seed. Fills any tenant table with realistic random rows so every module can be
-- reviewed with data. Every row is recorded in demo_seed.rows; demo_seed.clear(tenant) removes them
-- (rows it can't remove stay listed). Service role only; nothing in the app calls this.
--
--   SELECT demo_seed.fill('<tenant>', 'crm.contacts', 12);   -- returns rows added
--   SELECT * FROM demo_seed.log ORDER BY at DESC;              -- what failed and why
--   SELECT demo_seed.clear('<tenant>');                        -- remove it all
--
-- Never seeds tables that send things (campaigns, social posts, WhatsApp, webhooks) or change access.
-- Accounting invoices/expenses come from accounting.load_sample_data, which posts proper journals.

CREATE SCHEMA IF NOT EXISTS demo_seed;
REVOKE ALL ON SCHEMA demo_seed FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS demo_seed.rows (
  tenant_id uuid NOT NULL,
  tbl regclass NOT NULL,
  row_id text NOT NULL,
  seq bigserial,
  created_at timestamptz DEFAULT now()
);
CREATE INDEX IF NOT EXISTS rows_tenant ON demo_seed.rows (tenant_id, seq);
CREATE TABLE IF NOT EXISTS demo_seed.log (tenant_id uuid, tbl text, ok int, failed int, last_error text, at timestamptz DEFAULT now());

-- A plausible value for one column, from its name and type
CREATE OR REPLACE FUNCTION demo_seed.guess(p_col text, p_type text, p_i integer)
RETURNS text LANGUAGE plpgsql AS $function$
DECLARE
  c text := lower(p_col);
  first text[] := ARRAY['Aisha','Omar','Liam','Sofia','Yusuf','Mei','Carlos','Priya','Noah','Fatima','Ethan','Zara','Lucas','Amara','Hassan','Elena','Ravi','Chloe','Ibrahim','Nina'];
  last text[] := ARRAY['Khan','Smith','Garcia','Patel','Chen','Al Mansoori','Okafor','Rossi','Kim','Hughes','Nasser','Silva','Ahmed','Novak','Ito','Haddad','Brown','Mehta','Lopez','Wright'];
  cos text[] := ARRAY['Gulf Retail FZE','Blue Harbor Trading','Nimbus Foods','Atlas Logistics','Crescent Pharma','Summit Builders','Oasis Hospitality','Falcon Motors','Pearl Textiles','Zenith Electronics','Desert Rose Cafe','Northwind Supplies','Horizon Clinics','Silverline Media','Cedar Furniture'];
  things text[] := ARRAY['Linen shirt','Office chair','Espresso beans 1kg','LED panel','Steel bolts M8','Cotton towel','Printer toner','Laptop stand','Rice 25kg','Cooking oil 5L','Safety gloves','Wireless mouse','Shipping carton','Paint 4L','Water filter'];
  words text[] := ARRAY['Quarterly review','Website refresh','Warehouse move','Q4 campaign','New store opening','Supplier onboarding','Annual audit','Payroll update','Fleet service','Customer onboarding','Price review','Stock count','Training day','Product launch','Expansion plan'];
  fn text := first[1 + (p_i * 7) % 20];
  ln text := last[1 + (p_i * 13) % 20];
BEGIN
  IF p_type IN ('uuid') THEN RETURN NULL; END IF;
  IF p_type = 'boolean' THEN RETURN (random() < 0.5)::text; END IF;
  IF p_type IN ('date') THEN RETURN (current_date - (random()*120)::int + 10)::text; END IF;
  IF p_type LIKE 'timestamp%' THEN RETURN (now() - (random()*120 || ' days')::interval)::text; END IF;
  IF p_type IN ('time without time zone','time') THEN RETURN (time '08:00' + ((random()*9)::int || ' hours')::interval)::text; END IF;
  IF p_type IN ('integer','bigint','smallint') THEN
    IF c ~ '(qty|quantity|units|count|stock|level|hours|days|seats|capacity)' THEN RETURN (1 + (random()*80)::int)::text; END IF;
    IF c ~ '(year)' THEN RETURN '2026'; END IF;
    IF c ~ '(month)' THEN RETURN (1 + (random()*11)::int)::text; END IF;
    IF c ~ '(sort|position|order|rank|priority|step|seq)' THEN RETURN p_i::text; END IF;
    RETURN (1 + (random()*50)::int)::text;
  END IF;
  IF p_type IN ('numeric','double precision','real','money') THEN
    IF c ~ '(rate|percent|pct|probability|margin|discount|tax)' THEN RETURN round((random()*20)::numeric, 2)::text; END IF;
    IF c ~ '(qty|quantity|units|hours)' THEN RETURN (1 + (random()*40)::int)::text; END IF;
    IF c ~ '(lat)' THEN RETURN round((25 + random())::numeric, 5)::text; END IF;
    IF c ~ '(lng|lon)' THEN RETURN round((55 + random())::numeric, 5)::text; END IF;
    RETURN round((50 + random()*9500)::numeric, 2)::text;
  END IF;
  IF p_type IN ('jsonb','json') THEN RETURN '{}'; END IF;
  IF p_type = 'ARRAY' THEN RETURN '{}'; END IF;
  IF c ~ 'email' THEN RETURN lower(fn) || '.' || lower(replace(ln,' ','')) || p_i || '@example.com'; END IF;
  IF c ~ '(phone|mobile|whatsapp)' THEN RETURN '+97150' || lpad((1000000 + p_i * 7919 % 8999999)::text, 7, '0'); END IF;
  IF c ~ '(currency)' THEN RETURN 'AED'; END IF;
  IF c ~ '(country)' THEN RETURN 'AE'; END IF;
  IF c ~ '(city)' THEN RETURN (ARRAY['Dubai','Abu Dhabi','Sharjah','Ajman'])[1 + p_i % 4]; END IF;
  IF c ~ '(address|street)' THEN RETURN (10 + p_i) || ' Sheikh Zayed Road, Dubai'; END IF;
  IF c ~ '(url|website|link)' THEN RETURN 'https://example.com/' || p_i; END IF;
  IF c ~ '(sku|code|number|ref|reference)' THEN RETURN upper(left(regexp_replace(c,'[^a-z]','','g'),3)) || '-' || lpad((1000 + p_i)::text, 5, '0'); END IF;
  IF c ~ '(first_name)' THEN RETURN fn; END IF;
  IF c ~ '(last_name|surname)' THEN RETURN ln; END IF;
  IF c ~ '(company|vendor|supplier|customer|account|org|business|legal)' THEN RETURN cos[1 + p_i % 15]; END IF;
  IF c ~ '(product|item)' THEN RETURN things[1 + p_i % 15]; END IF;
  IF c ~ '(full_name|person|employee|contact|guest|patient|owner|assignee|driver)' THEN RETURN fn || ' ' || ln; END IF;
  IF c ~ '(title|subject|name|label|heading)' THEN RETURN words[1 + p_i % 15]; END IF;
  IF c ~ '(description|notes|note|body|summary|details|comment|message|reason|content)' THEN RETURN 'Sample: ' || lower(words[1 + p_i % 15]) || ' for ' || cos[1 + p_i % 15] || '.'; END IF;
  IF c ~ '(color|colour)' THEN RETURN '#16140f'; END IF;
  IF c ~ '(unit|uom)' THEN RETURN 'pcs'; END IF;
  RETURN initcap(replace(c,'_',' ')) || ' ' || p_i;
END $function$;

-- A name that fits the table: people for employees, companies for customers, products for items
CREATE OR REPLACE FUNCTION demo_seed.name_for(p_tbl text, p_col text, p_i integer)
RETURNS text LANGUAGE plpgsql AS $function$
DECLARE t text := lower(p_tbl); c text := lower(p_col);
  first text[] := ARRAY['Aisha','Omar','Liam','Sofia','Yusuf','Mei','Carlos','Priya','Noah','Fatima','Ethan','Zara','Lucas','Amara','Hassan','Elena','Ravi','Chloe','Ibrahim','Nina'];
  last text[] := ARRAY['Khan','Smith','Garcia','Patel','Chen','Al Mansoori','Okafor','Rossi','Kim','Hughes','Nasser','Silva','Ahmed','Novak','Ito','Haddad','Brown','Mehta','Lopez','Wright'];
  cos text[] := ARRAY['Gulf Retail FZE','Blue Harbor Trading','Nimbus Foods','Atlas Logistics','Crescent Pharma','Summit Builders','Oasis Hospitality','Falcon Motors','Pearl Textiles','Zenith Electronics','Desert Rose Cafe','Northwind Supplies','Horizon Clinics','Silverline Media','Cedar Furniture','Marina Bay Traders','Sahara Steel','Lotus Beauty','Emerald Agro','Coral Tech'];
  things text[] := ARRAY['Linen shirt','Office chair','Espresso beans 1kg','LED panel 60x60','Steel bolts M8','Cotton towel','Printer toner','Laptop stand','Rice 25kg','Cooking oil 5L','Safety gloves','Wireless mouse','Shipping carton','Paint 4L','Water filter','Desk lamp','Hand sanitiser 500ml','Copy paper A4','Bluetooth speaker','Yoga mat'];
  projs text[] := ARRAY['Website refresh','Warehouse move','Q4 campaign','New store opening','Supplier onboarding','Annual audit','ERP rollout','Fleet service plan','Customer portal','Price review','Year-end stock count','Staff training','Product launch','Dubai expansion','Mobile app v2','Brand refresh','Cost reduction','Office fit-out','Loyalty programme','Data clean-up'];
  n int := 1 + abs(p_i) % 20;
BEGIN
  IF c NOT IN ('name','display_name','full_name','title','legal_name','company_name','customer_name','vendor_name') THEN RETURN NULL; END IF;
  IF c IN ('company_name','customer_name','vendor_name','legal_name') THEN RETURN cos[n]; END IF;
  IF t ~ '(employee|contact|people|person|candidate|applicant|guest|patient|member|staff|technician|driver|crew|teacher|student|guardian|lead|contractor|signer|cardholder|user|franchisee|seller)' THEN RETURN first[n] || ' ' || last[1 + (abs(p_i)*7) % 20]; END IF;
  IF t ~ '(compan|customer|vendor|supplier|partner|account|buyer|entit|prospect|intermediar)' THEN RETURN cos[n]; END IF;
  IF t ~ '(item|product|variant|drug|part|sku|listing|addon|menu|package)' THEN RETURN things[n]; END IF;
  IF t ~ '(location|warehouse|site|propert|store|branch|bin|room|ward|area)' THEN RETURN (ARRAY['Dubai Main','Abu Dhabi Hub','Sharjah Depot','Jebel Ali WH','Al Quoz Store','Marina Branch'])[1 + abs(p_i) % 6]; END IF;
  IF t ~ '(department|team|unit)' THEN RETURN (ARRAY['Sales','Finance','Operations','HR','Marketing','IT','Customer Success','Procurement'])[1 + abs(p_i) % 8]; END IF;
  RETURN projs[n];
END $function$;

-- Values a CHECK constraint allows for a column, e.g. status IN ('draft','sent')
CREATE OR REPLACE FUNCTION demo_seed.allowed(p_tbl regclass, p_col text)
RETURNS text[] LANGUAGE sql STABLE AS $function$
  SELECT array_agg(DISTINCT m[1]) FROM (
    SELECT regexp_matches(pg_get_constraintdef(con.oid), '''([^'']+)''', 'g') m
    FROM pg_constraint con
    WHERE con.conrelid = p_tbl AND con.contype = 'c'
      AND pg_get_constraintdef(con.oid) ~ ('\m' || p_col || '\M')
      AND pg_get_constraintdef(con.oid) ~* '(ANY|IN|=)'
  ) s;
$function$;

-- Fill one table with p_n rows. Each row tries a full record first, then only the required and
-- key columns (which gets past cross-column rules like end_date >= start_date).
CREATE OR REPLACE FUNCTION demo_seed.fill(p_tenant uuid, p_tbl regclass, p_n integer DEFAULT 12)
RETURNS integer LANGUAGE plpgsql AS $function$
DECLARE
  col record; i int; attempt int; ok int := 0; bad int := 0; lasterr text;
  cols text; vals text; v text; ref record; allowed text[]; pkcol text; newid text;
BEGIN
  SELECT a.attname INTO pkcol FROM pg_index ix JOIN pg_attribute a ON a.attrelid = ix.indrelid AND a.attnum = ANY(ix.indkey)
   WHERE ix.indrelid = p_tbl AND ix.indisprimary LIMIT 1;
  FOR i IN 1..p_n LOOP
   FOR attempt IN 1..2 LOOP
    cols := ''; vals := '';
    FOR col IN
      SELECT a.attname AS name, format_type(a.atttypid, a.atttypmod) AS ftype,
             CASE WHEN t.typcategory = 'A' THEN 'ARRAY' ELSE format_type(a.atttypid, NULL) END AS btype,
             a.attnotnull AS notnull, (ad.adbin IS NOT NULL) AS has_default, (a.attidentity <> '' OR a.attgenerated <> '') AS auto,
             t.typtype AS typtype
      FROM pg_attribute a JOIN pg_type t ON t.oid = a.atttypid
      LEFT JOIN pg_attrdef ad ON ad.adrelid = a.attrelid AND ad.adnum = a.attnum
      WHERE a.attrelid = p_tbl AND a.attnum > 0 AND NOT a.attisdropped
    LOOP
      CONTINUE WHEN col.auto;
      CONTINUE WHEN attempt = 2 AND col.name <> 'tenant_id' AND NOT (col.notnull AND NOT col.has_default)
        AND col.name !~ '^(name|title|full_name|first_name|last_name|email|phone|status|stage|amount|total|price|start_date|due_date|date|description|sku|code)$';
      CONTINUE WHEN attempt = 2 AND col.name ~ '(end_date|_url$)' AND NOT (col.notnull AND NOT col.has_default);
      v := NULL;
      IF col.name = 'tenant_id' THEN v := quote_literal(p_tenant::text);
      ELSE
        SELECT cl.oid::regclass AS parent, pa.attname AS pcol,
               EXISTS (SELECT 1 FROM pg_attribute x WHERE x.attrelid = cl.oid AND x.attname = 'tenant_id' AND NOT x.attisdropped) AS ptenant
          INTO ref
          FROM pg_constraint fk
          JOIN pg_class cl ON cl.oid = fk.confrelid
          JOIN pg_attribute pa ON pa.attrelid = fk.confrelid AND pa.attnum = fk.confkey[1]
          JOIN pg_attribute ca ON ca.attrelid = fk.conrelid AND ca.attnum = fk.conkey[1]
         WHERE fk.conrelid = p_tbl AND fk.contype = 'f' AND ca.attname = col.name AND array_length(fk.conkey,1) = 1
         LIMIT 1;
        IF ref.parent IS NOT NULL THEN
          IF ref.parent::text = 'auth.users' THEN
            EXECUTE 'SELECT user_id::text FROM public.tenant_members WHERE tenant_id = $1 LIMIT 1' INTO v USING p_tenant;
          ELSIF ref.ptenant THEN
            EXECUTE format('SELECT %I::text FROM %s WHERE tenant_id = $1 ORDER BY random() LIMIT 1', ref.pcol, ref.parent) INTO v USING p_tenant;
          ELSE
            EXECUTE format('SELECT %I::text FROM %s ORDER BY random() LIMIT 1', ref.pcol, ref.parent) INTO v;
          END IF;
          IF v IS NULL AND NOT col.notnull THEN CONTINUE; END IF;
          IF v IS NOT NULL THEN v := quote_literal(v); END IF;
        ELSIF col.has_default AND col.btype IN ('numeric','integer','bigint') AND col.name ~ '(quantity|stock|value|balance|paid|outstanding|on_hand|reserved|allocated|posted|total)' THEN CONTINUE;
        ELSIF col.has_default AND col.name NOT IN ('status','stage','state','priority','type','kind','category') THEN
          IF col.btype IN ('uuid','boolean') OR col.name ~ '(created|updated|_at$|^id$)'
             OR (col.btype LIKE 'timestamp%' AND col.name !~ '(due|start|end|date|scheduled|expires|closes|opens)') THEN CONTINUE; END IF;
        END IF;
        IF v IS NULL THEN
          IF col.typtype = 'e' THEN
            EXECUTE format('SELECT quote_literal(e::text) FROM unnest(enum_range(NULL::%s)) e ORDER BY random() LIMIT 1', col.ftype) INTO v;
          ELSE
            allowed := demo_seed.allowed(p_tbl, col.name);
            IF allowed IS NOT NULL AND col.btype NOT IN ('uuid','boolean','date','integer','numeric','bigint','smallint') AND col.btype NOT LIKE 'timestamp%' THEN
              v := quote_literal(allowed[1 + floor(random() * array_length(allowed,1))::int]);
            ELSIF col.btype = 'uuid' THEN
              IF col.notnull AND NOT col.has_default THEN v := quote_literal(gen_random_uuid()::text); ELSE CONTINUE; END IF;
            ELSE
              v := coalesce(demo_seed.name_for(p_tbl::text, col.name, i + (random()*1000)::int), demo_seed.guess(col.name, col.btype, i + (random()*1000)::int));
              IF v IS NULL THEN CONTINUE; END IF;
              v := quote_literal(v);
            END IF;
          END IF;
        END IF;
      END IF;
      IF v IS NULL THEN CONTINUE; END IF;
      cols := cols || CASE WHEN cols = '' THEN '' ELSE ',' END || quote_ident(col.name);
      vals := vals || CASE WHEN vals = '' THEN '' ELSE ',' END || v || '::' || col.ftype;
    END LOOP;
    BEGIN
      EXECUTE format('INSERT INTO %s (%s) VALUES (%s) RETURNING %s::text', p_tbl, cols, vals, coalesce(quote_ident(pkcol), 'NULL')) INTO newid;
      INSERT INTO demo_seed.rows (tenant_id, tbl, row_id) VALUES (p_tenant, p_tbl, coalesce(newid, ''));
      ok := ok + 1;
      EXIT;
    EXCEPTION WHEN OTHERS THEN
      IF attempt = 2 THEN bad := bad + 1; END IF;
      lasterr := SQLERRM;
    END;
   END LOOP;
  END LOOP;
  INSERT INTO demo_seed.log (tenant_id, tbl, ok, failed, last_error) VALUES (p_tenant, p_tbl::text, ok, bad, lasterr);
  RETURN ok;
END $function$;

-- Remove what the seed added, newest first, three passes so children go before parents.
-- Rows that still can't be removed stay listed in demo_seed.rows.
CREATE OR REPLACE FUNCTION demo_seed.clear(p_tenant uuid)
RETURNS int LANGUAGE plpgsql AS $function$
DECLARE r record; pkcol text; n int := 0; pass int;
BEGIN
  FOR pass IN 1..3 LOOP
    FOR r IN SELECT * FROM demo_seed.rows WHERE tenant_id = p_tenant AND row_id <> '' ORDER BY seq DESC LOOP
      SELECT a.attname INTO pkcol FROM pg_index ix JOIN pg_attribute a ON a.attrelid = ix.indrelid AND a.attnum = ANY(ix.indkey)
       WHERE ix.indrelid = r.tbl AND ix.indisprimary LIMIT 1;
      BEGIN
        IF EXISTS (SELECT 1 FROM pg_attribute WHERE attrelid = r.tbl AND attname = 'stock_value' AND NOT attisdropped) THEN
          BEGIN EXECUTE format('UPDATE %s SET quantity = 0, stock_value = 0 WHERE %I::text = $1 AND tenant_id = $2', r.tbl, pkcol) USING r.row_id, p_tenant;
          EXCEPTION WHEN OTHERS THEN NULL; END;
        END IF;
        EXECUTE format('DELETE FROM %s WHERE %I::text = $1 AND tenant_id = $2', r.tbl, pkcol) USING r.row_id, p_tenant;
        DELETE FROM demo_seed.rows WHERE seq = r.seq;
        n := n + 1;
      EXCEPTION WHEN OTHERS THEN NULL;
      END;
    END LOOP;
  END LOOP;
  DELETE FROM demo_seed.rows WHERE tenant_id = p_tenant AND row_id = '';
  RETURN n;
END $function$;

REVOKE ALL ON ALL FUNCTIONS IN SCHEMA demo_seed FROM PUBLIC, anon, authenticated;
REVOKE ALL ON ALL TABLES IN SCHEMA demo_seed FROM PUBLIC, anon, authenticated;
