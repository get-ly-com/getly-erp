-- 4650: server code that signs in as a company user now counts as two-step verified (aal2).
--
-- Found 2026-12-12 after 4640. These functions set request.jwt.claims to act as a
-- company user but left out 'aal'. In companies with access.policy.mfa_enforced
-- (141), access.policy_block returns 'mfa' for owners and admins, so any module
-- function that calls require_member / require_manager refuses them with
-- "Two-step sign-in is required". Proven in a rolled-back test on Northwind:
-- accounting.record_payment (behind card checkout, payment links, statement links
-- and mobile money) failed before this change and succeeds after it.
--
-- Changed (server-only paths, triggered by a payment provider, device, inbound
-- channel, identity provider or a timer; no person is signing in):
--   accounting.pay_checkout_paid, public.statement_link_paid, accounting.mm_record,
--   accounting.money_autopost_srv, public.scim_call, commerce.cw_tunnel_event,
--   commerce.pk_device_event, marketing.channel_inbound, planning.report_srv_render_data,
--   brain.company_numbers, analytics.forecast_daily, core.ai_run_due
-- NOT changed (a person acts through a side channel, so the company's two-step rule
-- still applies until the founder decides otherwise):
--   planning.slack_act, planning.morning_act_as, analytics.alert_act_as
--
-- Each function's own definition is rewritten in place: only the claims built for
-- set_config('request.jwt.claims', ...) gain 'aal', 'aal2'. The block fails if a
-- function is missing or nothing was changed, so a drifted definition cannot be
-- half-applied.

DO $$
DECLARE
  f text;
  v_oid oid;
  v_def text;
  v_new text;
  v_before int;
  v_after int;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'accounting.pay_checkout_paid', 'public.statement_link_paid', 'accounting.mm_record',
    'accounting.money_autopost_srv', 'public.scim_call', 'commerce.cw_tunnel_event',
    'commerce.pk_device_event', 'marketing.channel_inbound', 'planning.report_srv_render_data',
    'brain.company_numbers', 'analytics.forecast_daily', 'core.ai_run_due'
  ] LOOP
    SELECT p.oid INTO v_oid FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
     WHERE n.nspname = split_part(f, '.', 1) AND p.proname = split_part(f, '.', 2);
    IF v_oid IS NULL THEN RAISE EXCEPTION '4650: % not found', f; END IF;
    IF (SELECT count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
         WHERE n.nspname = split_part(f, '.', 1) AND p.proname = split_part(f, '.', 2)) > 1 THEN
      RAISE EXCEPTION '4650: % has more than one version', f;
    END IF;
    v_def := pg_get_functiondef(v_oid);
    IF v_def ~ '''aal''' THEN CONTINUE; END IF;   -- already done
    v_before := (SELECT count(*) FROM regexp_matches(v_def, '''role''\s*,\s*''authenticated''', 'g'));
    v_new := regexp_replace(v_def, '(''role''\s*,\s*''authenticated'')', '\1, ''aal'', ''aal2''', 'g');
    v_after := (SELECT count(*) FROM regexp_matches(v_new, '''aal''\s*,\s*''aal2''', 'g'));
    IF v_before = 0 OR v_after <> v_before THEN
      RAISE EXCEPTION '4650: % expected claims to change (found %, changed %)', f, v_before, v_after;
    END IF;
    EXECUTE v_new;
    RAISE NOTICE '4650: % updated (% claim sets)', f, v_after;
  END LOOP;
END $$;
