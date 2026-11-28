-- UAE cleaning company flow check for 1671. Run inside BEGIN ... ROLLBACK after the migration; it always ends with RAISE, so nothing is kept.
DO $t$
DECLARE
  uid uuid := gen_random_uuid(); other uuid := gen_random_uuid();
  t uuid; cust uuid; v jsonb; r jsonb := '[]'::jsonb; n int;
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

  PERFORM field.save_agreement(t, null, jsonb_build_object('title','Common areas Mon-Fri','customer_id',cust,'visit_days',jsonb_build_array(1,2,3,4,5),'next_visit',current_date,'status','active','bill_visits',false));
  PERFORM field.save_agreement(t, null, jsonb_build_object('title','Monthly deep clean','customer_id',cust,'every_months',1,'next_visit',current_date,'status','active'));
  SELECT jsonb_agg(jsonb_build_object('title',title,'days',visit_days,'next',next_visit,'months',every_months)) INTO v FROM field.agreements WHERE tenant_id=t;
  r := r || jsonb_build_object('s','saved agreements','out',v);
  SELECT to_jsonb(field.run_agreements(t)) INTO v;
  r := r || jsonb_build_object('s','run_agreements','out',v);
  SELECT jsonb_build_object('dows', jsonb_agg(DISTINCT extract(isodow FROM window_start AT TIME ZONE 'Asia/Dubai')), 'local_start_hours', jsonb_agg(DISTINCT extract(hour FROM window_start AT TIME ZONE 'Asia/Dubai'))) INTO v FROM field.jobs j JOIN field.agreements a ON a.id=j.agreement_id WHERE j.tenant_id=t AND a.visit_days IS NOT NULL;
  r := r || jsonb_build_object('s','weekday visit days (expect 1-5 only)','out',v);
  SELECT count(*) INTO n FROM field.jobs j JOIN field.agreements a ON a.id=j.agreement_id WHERE j.tenant_id=t AND a.visit_days IS NOT NULL;
  r := r || jsonb_build_object('s','weekday visits in 14 days (expect 10)','out',n);
  SELECT jsonb_agg(jsonb_build_object('title',title,'next',next_visit)) INTO v FROM field.agreements WHERE tenant_id=t;
  r := r || jsonb_build_object('s','next visit after run','out',v);
  r := r || jsonb_build_object('s','board zone (expect Asia/Dubai)','out',(field.board(t, current_date))::jsonb->>'zone');
  BEGIN PERFORM field.save_agreement(t, null, jsonb_build_object('title','bad','customer_id',cust,'visit_days',jsonb_build_array(0,8),'next_visit',current_date));
    r := r || jsonb_build_object('s','bad weekdays rejected','ok',false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','bad weekdays rejected','ok',true,'err',SQLERRM); END;
  SELECT pack->'workflow_links'->0 INTO v FROM accounting.industry_packs WHERE code='cleaning_facility';
  r := r || jsonb_build_object('s','pack first link','out',v);
  r := '[]'::jsonb;
  EXECUTE 'RESET ROLE'; r := r || jsonb_build_object('s','step auto-tick (as engine)','out',core.step_service_agreement(t)); EXECUTE 'SET LOCAL ROLE authenticated';
  

  -- another signed-in user must not touch this company
  PERFORM set_config('request.jwt.claims', json_build_object('sub', other, 'role', 'authenticated', 'aal', 'aal2')::text, true);
  BEGIN PERFORM field.save_agreement(t, null, jsonb_build_object('title','x','customer_name','x','visit_days',jsonb_build_array(1),'next_visit',current_date));
    r := r || jsonb_build_object('s','outsider blocked','ok',false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','outsider blocked','ok',true,'err',SQLERRM); END;
  BEGIN PERFORM field.next_visit_day(current_date, ARRAY[1]::smallint[]); r := r || jsonb_build_object('s','helper closed to users','ok',false);
  EXCEPTION WHEN OTHERS THEN r := r || jsonb_build_object('s','helper closed to users','ok',true,'err',SQLERRM); END;
  RAISE EXCEPTION 'DRY_RESULT %', r::text;
END
$t$;
