-- 480: Ready-made staff roles for the company's own industry, built from its industry screens.
-- Industry screens don't name job titles, but each says what it is about: a customer (link = customer),
-- an item or stock (link = item), a running balance (balance), or needs a signature (sign).
-- From that, every company (any of the 1,339 sub-industries) gets five roles that fit its screens:
--
--   Supervisor       all record screens incl. approve/sign; sales, stock and reports to view
--   Customer desk    customer screens; CRM, quotes, point of sale; invoices to view
--   Operations       item/stock screens and screens with no link; inventory and production
--   Billing          balance screens; accounting and tax to create and edit; customers to view
--   Staff            every record screen to view and add to, nothing else
--
-- Each role names the record screens it gets (rec_<code>.<action>) and closes the rest (records.* deny),
-- and closes modules outside its job (<module>.* deny), so an employee added as a Viewer with one of these
-- roles sees a short menu. Self-service (My Work, own leave and expenses, chat, calendar) stays open.
-- Running it again only adds roles that are missing; roles the company changed are left alone.

CREATE OR REPLACE FUNCTION public.access_install_industry_roles(p_tenant uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  types jsonb;
  spec record;
  v_role uuid;
  n int := 0;
  -- open to every staff role: their own work and talking to colleagues
  everyday text[] := ARRAY['hr', 'chat', 'discuss', 'docs', 'scheduler', 'meetings', 'brain'];
BEGIN
  PERFORM access.require_manager(p_tenant);
  types := commerce.ir_types(p_tenant);

  FOR spec IN SELECT * FROM (VALUES
    ('Supervisor', 'manager', 'Runs the floor: every industry screen including approving and signing, and sales and stock to view.',
       'all', ARRAY['view','create','edit','delete','approve','export'],
       ARRAY['records','crm','inventory','analytics','projects','field','workforce','pos','manufacturing'], ARRAY['view','create','edit','approve']),
    ('Customer desk', 'staff', 'Front desk and sales: customer screens, contacts, quotes and the till.',
       'customer', ARRAY['view','create','edit'],
       ARRAY['records','crm','pos','commerce','shop','subscriptions'], ARRAY['view','create','edit']),
    ('Operations', 'staff', 'The work itself: stock and job screens, stock and production.',
       'item', ARRAY['view','create','edit'],
       ARRAY['records','inventory','manufacturing','field','projects','iot'], ARRAY['view','create','edit']),
    ('Billing', 'staff', 'Charges and payments: balance screens, invoices, receipts and tax.',
       'balance', ARRAY['view','create','edit','export'],
       ARRAY['records','accounting','tax','einvoice','revenue','crm'], ARRAY['view','create','edit','export']),
    ('Staff', 'staff', 'Everyone else: can look up and add to every industry screen, nothing more.',
       'all', ARRAY['view','create'],
       ARRAY['records'], ARRAY['view'])
  ) s(name, tier, description, screens, screen_actions, modules, module_actions)
  LOOP
    CONTINUE WHEN EXISTS (SELECT 1 FROM access.roles WHERE tenant_id = p_tenant AND lower(name) = lower(spec.name));
    INSERT INTO access.roles (tenant_id, name, description, tier, created_by)
      VALUES (p_tenant, spec.name, spec.description, spec.tier, auth.uid()) RETURNING id INTO v_role;

    -- the record screens this job uses
    INSERT INTO access.role_permissions (role_id, perm_key, effect)
    SELECT DISTINCT v_role, 'rec_' || (t ->> 'code') || '.' || a, 'allow'
    FROM jsonb_array_elements(types) t CROSS JOIN unnest(spec.screen_actions) a
    WHERE spec.screens = 'all'
       OR (spec.screens = 'customer' AND t ->> 'link' = 'customer')
       OR (spec.screens = 'item' AND coalesce(t ->> 'link', '') <> 'customer')
       OR (spec.screens = 'balance' AND (t ? 'balance' OR t ? 'delta'));
    -- every other record screen is closed (a rule on one screen beats this)
    INSERT INTO access.role_permissions (role_id, perm_key, effect) VALUES (v_role, 'records.*', 'deny');

    -- the modules this job uses
    INSERT INTO access.role_permissions (role_id, perm_key, effect)
    SELECT DISTINCT v_role, p.key, 'allow' FROM access.permissions p
    WHERE p.module = ANY (spec.modules) AND p.module <> 'records' AND p.action = ANY (spec.module_actions);
    -- and the ones it doesn't are closed
    INSERT INTO access.role_permissions (role_id, perm_key, effect)
    SELECT DISTINCT v_role, p.module || '.*', 'deny' FROM access.permissions p
    WHERE NOT (p.module = ANY (spec.modules)) AND NOT (p.module = ANY (everyday)) AND p.module <> 'records';
    n := n + 1;
  END LOOP;

  PERFORM access.log(p_tenant, 'template_installed', NULL, NULL, jsonb_build_object('industry', 'own screens', 'roles', n));
  RETURN n;
END;
$function$;
REVOKE ALL ON FUNCTION public.access_install_industry_roles(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.access_install_industry_roles(uuid) TO authenticated;
