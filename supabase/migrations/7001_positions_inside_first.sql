-- 7001: Look inside first. Joins Positions (7000) to the internal Opportunities board (8093).
-- A vacant seat can be posted to staff as a 'role' opportunity carrying the seat's role skills.
-- HR sees the best internal matches for a vacant seat (skills of its role profile against staff skills).
-- When HR accepts someone on a seat's opportunity, that person is put in the seat (position_fill),
-- so the job title, department and role link all follow.

ALTER TABLE hr.opportunities ADD COLUMN IF NOT EXISTS position_id UUID REFERENCES hr.positions(id) ON DELETE SET NULL;
CREATE UNIQUE INDEX IF NOT EXISTS opportunities_open_position_uq ON hr.opportunities (position_id) WHERE position_id IS NOT NULL AND status = 'open';

-- Skills a seat needs: its role profile's skills, must-haves first.
CREATE OR REPLACE FUNCTION hr.pos_skill_ids(p_position UUID)
RETURNS UUID[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT coalesce(array_agg(rs.skill_id ORDER BY rs.must_have DESC, rs.level DESC), '{}')
  FROM hr.positions p JOIN hr.role_skills rs ON rs.role_id = p.role_id AND rs.tenant_id = p.tenant_id
  WHERE p.id = p_position
$$;

-- Drawer data for one seat: open inside posting (with interest count) and the five best internal matches.
CREATE OR REPLACE FUNCTION hr.position_inside(p_tenant UUID, p_id UUID)
RETURNS JSONB LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.positions; v_skills UUID[]; o hr.opportunities;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  SELECT * INTO r FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Position not found'; END IF;
  v_skills := hr.pos_skill_ids(p_id);
  SELECT * INTO o FROM hr.opportunities WHERE position_id = p_id AND status = 'open' LIMIT 1;
  RETURN jsonb_build_object(
    'skill_count', cardinality(v_skills),
    'posting', CASE WHEN o.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id', o.id, 'closes_on', o.closes_on,
      'interested', (SELECT count(*) FROM hr.opportunity_interest i WHERE i.opportunity_id = o.id AND i.status = 'interested')) END,
    'matches', CASE WHEN cardinality(v_skills) = 0 THEN '[]'::jsonb ELSE coalesce((
      SELECT jsonb_agg(z.j ORDER BY (z.j->'match'->>'score')::numeric DESC) FROM (
        SELECT jsonb_build_object('employee_id', e.id, 'name', concat_ws(' ', e.first_name, e.last_name),
               'job_title', e.job_title, 'match', hr.tm_match(e.id, v_skills)) j
        FROM hr.employees e
        WHERE e.tenant_id = p_tenant AND (e.end_date IS NULL OR e.end_date >= current_date)
          AND e.id IS DISTINCT FROM r.employee_id
        ORDER BY (hr.tm_match(e.id, v_skills)->>'score')::numeric DESC NULLS LAST
        LIMIT 5) z
      WHERE (z.j->'match'->>'score')::numeric > 0), '[]'::jsonb) END);
END $$;

-- Post a vacant seat to staff as an internal role opportunity.
CREATE OR REPLACE FUNCTION hr.position_post_inside(p_tenant UUID, p_id UUID, p_closes DATE DEFAULT NULL, p_note TEXT DEFAULT NULL)
RETURNS UUID LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE r hr.positions; v_title TEXT; v_id UUID;
BEGIN
  PERFORM hr.pos_require_hr(p_tenant);
  SELECT * INTO r FROM hr.positions WHERE id = p_id AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Position not found'; END IF;
  IF r.status <> 'active' THEN RAISE EXCEPTION 'Reopen the position before posting it'; END IF;
  IF r.employee_id IS NOT NULL THEN RAISE EXCEPTION 'Someone already sits in this position'; END IF;
  IF p_closes IS NOT NULL AND p_closes < current_date THEN RAISE EXCEPTION 'The closing date is in the past'; END IF;
  IF length(p_note) > 2000 THEN RAISE EXCEPTION 'Note is too long'; END IF;
  IF EXISTS (SELECT 1 FROM hr.opportunities WHERE position_id = p_id AND status = 'open') THEN
    RAISE EXCEPTION 'This position is already posted to staff';
  END IF;
  SELECT title INTO v_title FROM hr.role_profiles WHERE id = r.role_id;
  INSERT INTO hr.opportunities (tenant_id, title, description, kind, department_id, skill_ids, closes_on, position_id)
  VALUES (p_tenant, left(coalesce(v_title, 'Open position') || ' (' || r.position_number || ')', 120),
          coalesce(nullif(btrim(p_note), ''), 'Open seat. Staff get first look before we hire outside.'),
          'role', r.department_id, hr.pos_skill_ids(p_id), p_closes, p_id)
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;

-- Same as 8093, plus: accepting someone on a seat's opportunity puts them in that seat.
CREATE OR REPLACE FUNCTION hr.opportunity_decide(p_tenant uuid, p_opportunity uuid, p_employee uuid, p_accept boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
declare o record; v_kind text; v_same boolean;
begin
  if hr.roles_role(p_tenant) <> 'manager' then raise exception 'Only HR managers can decide' using errcode = '42501'; end if;
  select * into o from hr.opportunities where id = p_opportunity and tenant_id = p_tenant for update;
  if not found then raise exception 'Opportunity not found'; end if;
  update hr.opportunity_interest set status = case when p_accept then 'accepted' else 'declined' end, decided_at = now()
   where opportunity_id = p_opportunity and employee_id = p_employee and status = 'interested';
  if not found then raise exception 'That person has no open interest here'; end if;
  if p_accept then
    if o.kind = 'role' then
      select e.department_id is not distinct from o.department_id or o.department_id is null into v_same from hr.employees e where e.id = p_employee;
      v_kind := case when v_same then 'sideways' else 'transfer' end;
      update hr.opportunities set status = 'filled' where id = o.id;
    else
      v_kind := 'project';
    end if;
    perform hr.mob_insert(p_tenant, p_employee, v_kind, case when o.kind = 'role' then o.title else null end,
      case when o.kind = 'role' then o.department_id else null end, coalesce(o.starts_on, current_date), null,
      'From opportunity: ' || o.title, 'marketplace', o.kind = 'role');
    if o.kind = 'role' and o.position_id is not null then
      perform hr.position_fill(p_tenant, o.position_id, p_employee, coalesce(o.starts_on, current_date));
    end if;
  end if;
end $$;

REVOKE ALL ON FUNCTION hr.pos_skill_ids(UUID) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION hr.position_inside(UUID, UUID), hr.position_post_inside(UUID, UUID, DATE, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION hr.position_inside(UUID, UUID), hr.position_post_inside(UUID, UUID, DATE, TEXT) TO authenticated;

NOTIFY pgrst, 'reload schema';
