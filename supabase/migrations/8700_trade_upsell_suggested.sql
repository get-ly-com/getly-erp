-- 8700: Trade bundle upsells at signup
-- After picking the first trade, suggest related trades based on category matching.
-- Free plan allows 1 trade; Starter allows 5 trades; Pro is unlimited.
-- This RPC returns 3-5 related trades that complement the first trade picked.

CREATE OR REPLACE FUNCTION core.get_suggested_trades(p_first_trade text, p_limit integer default 5)
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
  WITH first_trade AS (
    SELECT code, name, path, pack
    FROM core.packs
    WHERE pack_type = 'industry' AND code = p_first_trade
  ),
  -- Find similar trades by category matching (parent path similarity)
  related AS (
    SELECT p.code, p.name, p.path, p.pack,
           -- Rank by path similarity (how many path segments match)
           (SELECT COUNT(*) FROM unnest(string_to_array(p.path, ' > ')) segment
            WHERE ft.path LIKE '%' || segment || '%') as relevance
    FROM core.packs p, first_trade ft
    WHERE p.pack_type = 'industry'
      AND p.code != p_first_trade
      AND p.pack IS NOT NULL
      -- Same parent category or related industries
      AND (string_to_array(p.path, ' > ')[1:array_length(string_to_array(p.path, ' > '), 1)-1] =
           string_to_array(ft.path, ' > ')[1:array_length(string_to_array(ft.path, ' > '), 1)-1]
           OR p.path LIKE '%' || (string_to_array(ft.path, ' > '))[1] || '%')
    ORDER BY relevance DESC, p.name ASC
    LIMIT p_limit
  )
  SELECT coalesce(jsonb_agg(
    jsonb_build_object(
      'code', code,
      'name', name,
      'path', path,
      'pack', pack,
      'description', 'Related to ' || (SELECT name FROM first_trade)
    )
  ), '[]'::jsonb)
  FROM related;
$function$;

-- Pricing helper: return cost per trade for each plan tier
CREATE OR REPLACE FUNCTION public.get_trade_pricing(p_tenant uuid)
RETURNS jsonb
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO ''
AS $function$
  SELECT jsonb_build_object(
    'plan', sysadmin.tenant_plan(p_tenant),
    'can_add_trades', sysadmin.plan_limit(p_tenant, 'trades') IS NULL
                      OR (SELECT count(distinct c) FROM
                            unnest(array_cat(
                              array[(SELECT primary_code FROM core.tenant_classification WHERE tenant_id = p_tenant)],
                              coalesce((SELECT secondary FROM core.tenant_classification WHERE tenant_id = p_tenant), '{}'::text[])
                            )) c
                          WHERE c is not null) < sysadmin.plan_limit(p_tenant, 'trades'),
    'trades_used', (SELECT count(distinct c) FROM
                     unnest(array_cat(
                       array[(SELECT primary_code FROM core.tenant_classification WHERE tenant_id = p_tenant)],
                       coalesce((SELECT secondary FROM core.tenant_classification WHERE tenant_id = p_tenant), '{}'::text[])
                     )) c
                   WHERE c is not null),
    'trades_limit', sysadmin.plan_limit(p_tenant, 'trades'),
    'pricing', jsonb_build_object(
      'free', 'Upgrade to Starter',
      'starter', '5 trades - add more with Pro',
      'pro', 'Unlimited trades'
    )
  );
$function$;

-- RPC to add a secondary trade during onboarding upsell
CREATE OR REPLACE FUNCTION accounting.add_secondary_trade(p_tenant uuid, p_trade text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_plan text;
  v_trades_used integer;
  v_limit integer;
begin
  perform sysadmin.require_tenant_access(p_tenant);

  -- Check plan limits
  v_plan := sysadmin.tenant_plan(p_tenant);
  v_trades_used := (select count(distinct c) from
                    unnest(array_cat(
                      array[(select primary_code from core.tenant_classification where tenant_id = p_tenant)],
                      coalesce((select secondary from core.tenant_classification where tenant_id = p_tenant), '{}'::text[])
                    )) c
                   where c is not null);
  v_limit := sysadmin.plan_limit(p_tenant, 'trades');

  if v_limit is not null and v_trades_used >= v_limit then
    raise exception 'Trade limit reached for plan %', v_plan;
  end if;

  -- Verify trade exists
  if not exists (select 1 from core.packs where pack_type = 'industry' and code = p_trade) then
    raise exception 'Trade not found: %', p_trade;
  end if;

  -- Add secondary trade
  update core.tenant_classification
  set secondary = array_append(coalesce(secondary, '{}'::text[]), p_trade)
  where tenant_id = p_tenant;

  if not found then
    insert into core.tenant_classification (tenant_id, secondary)
    values (p_tenant, array[p_trade]);
  end if;

  perform sysadmin.log('trade_upsell_added', null, p_tenant, jsonb_build_object('trade', p_trade));

  return jsonb_build_object('success', true, 'trade', p_trade, 'plan', v_plan, 'trades_used', v_trades_used + 1);
end;
$function$;
