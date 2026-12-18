-- Restores the 8680-before functions. Columns on access.reviews are left in place (harmless).
select cron.unschedule('access-review-sweep') where exists (select 1 from cron.job where jobname = 'access-review-sweep');
drop function if exists access.review_sweep();
drop function if exists public.access_review_meta(uuid);
drop function if exists public.access_my_reviews(uuid);
drop function if exists public.access_start_review(uuid, text, text, date, uuid, int);
drop function if exists access.review_create(uuid, text, text, date, uuid, int, uuid);

create or replace function public.access_start_review(p_tenant uuid, p_name text)
returns uuid language plpgsql security definer set search_path to '' as $$
DECLARE v_id uuid;
BEGIN
  PERFORM access.require_manager(p_tenant);
  INSERT INTO access.reviews (tenant_id, name, created_by) VALUES (p_tenant, coalesce(nullif(trim(p_name), ''), 'Access review ' || to_char(now(), 'YYYY-MM')), auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO access.review_lines (review_id, user_id, snapshot)
  SELECT v_id, m.user_id, jsonb_build_object('base_role', m.role,
     'roles', (SELECT coalesce(jsonb_agg(r.name), '[]'::jsonb) FROM access.member_roles mr JOIN access.roles r ON r.id = mr.role_id WHERE mr.tenant_id = p_tenant AND mr.user_id = m.user_id),
     'allowed', (SELECT count(*) FROM access.effective(p_tenant, m.user_id) e WHERE e.allowed),
     'sensitive', (SELECT count(*) FROM access.effective(p_tenant, m.user_id) e JOIN access.permissions p ON p.key = e.perm_key WHERE e.allowed AND p.sensitive))
  FROM public.tenant_members m WHERE m.tenant_id = p_tenant;
  PERFORM access.log(p_tenant, 'review_started', NULL, NULL, jsonb_build_object('id', v_id));
  RETURN v_id;
END;
$$;
grant execute on function public.access_start_review(uuid, text) to authenticated;

create or replace function public.access_review_decide(p_tenant uuid, p_review uuid, p_user uuid, p_decision text)
returns void language plpgsql security definer set search_path to '' as $$
BEGIN
  PERFORM access.require_manager(p_tenant);
  IF p_decision NOT IN ('keep', 'revoke') THEN RAISE EXCEPTION 'Use keep or revoke'; END IF;
  IF p_user = auth.uid() THEN RAISE EXCEPTION 'Someone else must review your own access'; END IF;
  UPDATE access.review_lines l SET decision = p_decision, decided_by = auth.uid(), decided_at = now()
  FROM access.reviews r WHERE r.id = l.review_id AND r.id = p_review AND r.tenant_id = p_tenant AND r.status = 'open' AND l.user_id = p_user;
  IF NOT FOUND THEN RAISE EXCEPTION 'Not found'; END IF;
  IF p_decision = 'revoke' THEN
    DELETE FROM access.member_roles WHERE tenant_id = p_tenant AND user_id = p_user;
    DELETE FROM access.overrides WHERE tenant_id = p_tenant AND user_id = p_user AND effect = 'allow';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM access.review_lines WHERE review_id = p_review AND decision IS NULL) THEN
    UPDATE access.reviews SET status = 'closed', closed_at = now() WHERE id = p_review;
  END IF;
  PERFORM access.log(p_tenant, 'review_' || p_decision, NULL, p_user, jsonb_build_object('review', p_review));
END;
$$;
grant execute on function public.access_review_decide(uuid, uuid, uuid, text) to authenticated;
