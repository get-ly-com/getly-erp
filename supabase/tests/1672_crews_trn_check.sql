-- Checks for 1672. Run inside BEGIN ... ROLLBACK after the migration; each block ends with RAISE, so nothing is kept.
DO $t$
DECLARE
  uid uuid := gen_random_uuid(); other uuid := gen_random_uuid();
  t uuid; cust uuid; tech uuid; job uuid; plan uuid; vat uuid; v jsonb; r jsonb := '[]'::jsonb;
BEGIN
  INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, email_confirmed_at)
  VALUES (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dry-' || uid || '@example.invalid', '', now(), now(), '{}', '{}', now()),
         (other, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dry-' || other || '@example.invalid', '', now(), now(), '{}', '{}', now());
  PERFORM set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';
  t := (public.create_tenant('Dry Run Cleaning LLC')).id;
  PERFORM accounting.install_country_pack(t, 'AE');
  PERFORM accounting.install_industry_pack(t, 'cleaning_facility');
  INSERT INTO accounting.customers (tenant_id, name) VALUES (t, 'Marina Heights OA') RETURNING id INTO cust;

  -- TRN from signup
  PERFORM accounting.set_tax_number(t, '100123456700003');
  v := accounting.document_branding(t);
  r := r || jsonb_build_object('s','A TRN prints (label/number)','out',jsonb_build_object('label',v->>'tax_label','number',v->>'tax_number'));
  SELECT c INTO v FROM jsonb_array_elements(einvoice.tax_checks(t)->'checks') c WHERE c->>'key'='own_tax_number';
  r := r || jsonb_build_object('s','B tax check sees it','out',jsonb_build_object('status',v->>'status','finding',v->>'finding'));

  -- crew without login
  BEGIN tech := field.save_technician(t, null, '{"display_name":"Crew A - Ramesh","phone":"+971500000001","skills":["cleaning"],"work_start":"07:00","work_end":"16:00","work_days":[1,2,3,4,5,6]}'::jsonb);
    r := r || jsonb_build_object('s','C crew without login','ok', tech is not null);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','C crew without login','ok',false,'err',SQLERRM); END;
  BEGIN PERFORM field.save_technician(t, null, '{"display_name":"Crew B","work_start":"07:00","work_end":"16:00"}'::jsonb);
    r := r || jsonb_build_object('s','D second no-login crew','ok',true);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','D second no-login crew','ok',false,'err',SQLERRM); END;
  BEGIN PERFORM field.save_technician(t, null, jsonb_build_object('display_name','Stranger','user_id',other,'work_start','07:00','work_end','16:00'));
    r := r || jsonb_build_object('s','E non-member user rejected','ok',false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','E non-member user rejected','ok',true,'err',SQLERRM); END;
  BEGIN PERFORM field.save_technician(t, tech, '{"display_name":"Crew A - Ramesh K","work_start":"07:00","work_end":"16:00"}'::jsonb);
    r := r || jsonb_build_object('s','F edit no-login crew','ok',true);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','F edit no-login crew','ok',false,'err',SQLERRM); END;
  BEGIN v := to_jsonb(field.overview(t)); r := r || jsonb_build_object('s','G overview lists crews','ok',true,'out',jsonb_array_length(coalesce(v->'technicians','[]')));
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','G overview lists crews','ok',false,'err',SQLERRM); END;
  BEGIN v := to_jsonb(field.board(t, current_date)); r := r || jsonb_build_object('s','H board loads with crews','ok',true,'out',jsonb_array_length(coalesce(v->'technicians',v->'techs','[]')));
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','H board loads with crews','ok',false,'err',SQLERRM); END;

  -- plan with VAT -> invoice tax
  SELECT id INTO vat FROM accounting.tax_rates WHERE tenant_id=t AND rate=5 LIMIT 1;
  PERFORM billing.save_plan(t, null, jsonb_build_object('name','Contract','interval_unit','month','interval_count',1,'is_active',true,'tax_rate_id',vat,'prices',jsonb_build_array(jsonb_build_object('currency','AED','price',12000))));
  plan := (SELECT id FROM billing.plans WHERE tenant_id=t LIMIT 1);
  PERFORM billing.create_subscription(t, jsonb_build_object('customer_id',cust,'currency','AED','start_date',current_date,'due_days',30,'lines',jsonb_build_array(jsonb_build_object('plan_id',plan,'quantity',1))));
  PERFORM billing.run_billing(t, current_date, false);
  SELECT jsonb_build_object('subtotal',subtotal,'tax',tax_amount,'amount',amount) INTO v FROM accounting.invoices WHERE tenant_id=t LIMIT 1;
  r := r || jsonb_build_object('s','I plan with 5% VAT invoice (expect tax 600)','out',v);
  RAISE EXCEPTION 'DRY_RESULT %', r::text;
END
$t$;

DO $t$
DECLARE
  uid uuid := gen_random_uuid(); t uuid; cust uuid; tech uuid; job uuid; v jsonb; r jsonb := '[]'::jsonb; d date := current_date + 2;
BEGIN
  INSERT INTO auth.users (id, instance_id, aud, role, email, encrypted_password, created_at, updated_at, raw_app_meta_data, raw_user_meta_data, email_confirmed_at)
  VALUES (uid, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'dry-' || uid || '@example.invalid', '', now(), now(), '{}', '{}', now());
  PERFORM set_config('request.jwt.claims', json_build_object('sub', uid, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  EXECUTE 'SET LOCAL ROLE authenticated';
  t := (public.create_tenant('Dry Run Cleaning LLC')).id;
  PERFORM accounting.install_country_pack(t, 'AE');
  INSERT INTO accounting.customers (tenant_id, name) VALUES (t, 'Marina Heights OA') RETURNING id INTO cust;
  tech := field.save_technician(t, null, '{"display_name":"Crew A","work_start":"07:00","work_end":"16:00","work_days":[1,2,3,4,5,6,7]}'::jsonb);
  PERFORM field.save_agreement(t, null, jsonb_build_object('title','Lobby','customer_id',cust,'visit_days',jsonb_build_array(1,2,3,4,5,6,7),'next_visit',d,'status','active'));
  PERFORM field.run_agreements(t);
  job := (SELECT id FROM field.jobs WHERE tenant_id=t ORDER BY window_start LIMIT 1);
  BEGIN PERFORM field.schedule_job(t, job, tech, d, '08:00', 120, false);
    SELECT jsonb_build_object('tech', technician_id IS NOT NULL, 'status', status, 'local', to_char(scheduled_start AT TIME ZONE 'Asia/Dubai','YYYY-MM-DD HH24:MI')) INTO v FROM field.jobs WHERE id=job;
    r := r || jsonb_build_object('s','schedule job to no-login crew','ok',true,'out',v);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','schedule job to no-login crew','ok',false,'err',SQLERRM); END;
  BEGIN PERFORM field.set_status(t, job, 'on_site', '{}'::jsonb); PERFORM field.set_status(t, job, 'completed', '{"note":"Lobby done"}'::jsonb);
    SELECT jsonb_build_object('status', status) INTO v FROM field.jobs WHERE id=job;
    r := r || jsonb_build_object('s','manager completes it','ok',true,'out',v);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','manager completes it','ok',false,'err',SQLERRM); END;
  RAISE EXCEPTION 'DRY_RESULT %', r::text;
END
$t$;
