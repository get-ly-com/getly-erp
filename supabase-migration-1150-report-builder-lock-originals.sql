-- 1150: the original six report data sets now need their module's view permission too (1149 did this for the new
-- ones). Before, any member of the company, a viewer included, could total invoices by customer.
CREATE OR REPLACE FUNCTION analytics.report_def(p_dataset text)
 RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path TO ''
AS $function$
  SELECT coalesce(
    analytics.report_def_original(p_dataset) || jsonb_build_object(
      'perm', CASE p_dataset WHEN 'invoices' THEN 'accounting.view' WHEN 'deals' THEN 'crm.view' WHEN 'leads' THEN 'crm.view'
        WHEN 'bookings' THEN 'scheduler.view' WHEN 'items' THEN 'inventory.view' WHEN 'chats' THEN 'chat.view' END,
      'module', CASE p_dataset WHEN 'invoices' THEN 'Accounting' WHEN 'deals' THEN 'CRM' WHEN 'leads' THEN 'CRM'
        WHEN 'bookings' THEN 'Scheduler' WHEN 'items' THEN 'Inventory' WHEN 'chats' THEN 'Chat' END),
    analytics.report_def_more(p_dataset));
$function$;
