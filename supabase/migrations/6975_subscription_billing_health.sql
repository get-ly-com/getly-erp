-- 6975: Billing health, the numbers that show whether subscription billing works, for one company over a period:
--   billing run (bills on time, subscriptions left unbilled), card charges (success rate, time to charge, declines
--   recovered by retries), payment-provider notices (refunds and disputes, any not booked), webhooks to the company's
--   own systems (delivered, failed, delay), usage reported by its app, and emails to customers.
-- Read only: STABLE is safe here, nothing it calls writes (checked in a READ ONLY transaction).
BEGIN;

CREATE OR REPLACE FUNCTION billing.billing_health(p_tenant uuid, p_days int DEFAULT 30)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  days INT := least(greatest(coalesce(p_days, 30), 1), 365);
  since TIMESTAMPTZ;
  runs JSONB; cards JSONB; notices JSONB; hooks JSONB; usage JSONB; emails JSONB;
BEGIN
  PERFORM billing.require_reader(p_tenant);
  since := now() - make_interval(days => days);

  -- Billing run: a period bill should be made on (or just after) the day its period starts
  SELECT jsonb_build_object(
      'bills', count(*),
      -- a period that started before the subscription was entered is catch-up billing, not a late run
      'catch_up', count(*) FILTER (WHERE si.period_start < s.created_at::date),
      'on_time', count(*) FILTER (WHERE si.period_start >= s.created_at::date AND si.created_at::date - si.period_start <= 1),
      'late', count(*) FILTER (WHERE si.period_start >= s.created_at::date AND si.created_at::date - si.period_start > 1),
      'worst_days_late', coalesce(max(greatest(si.created_at::date - si.period_start, 0)) FILTER (WHERE si.period_start >= s.created_at::date), 0),
      'last_bill_at', max(si.created_at))
    INTO runs
    FROM billing.subscription_invoices si JOIN billing.subscriptions s ON s.id = si.subscription_id
    WHERE si.tenant_id = p_tenant AND si.created_at >= since AND si.kind NOT IN ('usage', 'proration');
  runs := runs || jsonb_build_object('unbilled_now', (SELECT count(*) FROM billing.subscriptions s
    WHERE s.tenant_id = p_tenant AND s.status IN ('active', 'past_due') AND s.next_billing_date < current_date
      AND (s.end_date IS NULL OR s.next_billing_date < s.end_date)));

  -- Card and bank debit charges on saved payment methods
  WITH c AS (SELECT * FROM billing.charges WHERE tenant_id = p_tenant AND created_at >= since),
  inv AS (SELECT invoice_id, bool_or(status = 'charged') paid, bool_or(status IN ('failed', 'needs_customer')) failed_once,
            min(created_at) FILTER (WHERE status IN ('failed', 'needs_customer')) first_fail
          FROM c GROUP BY invoice_id)
  SELECT jsonb_build_object(
      'tries', (SELECT count(*) FROM c),
      'charged', (SELECT count(*) FROM c WHERE status = 'charged'),
      'failed', (SELECT count(*) FROM c WHERE status = 'failed'),
      'needs_customer', (SELECT count(*) FROM c WHERE status = 'needs_customer'),
      'waiting', (SELECT count(*) FROM c WHERE status IN ('charging', 'pending')),
      'stuck', (SELECT count(*) FROM c WHERE status = 'charging' AND claimed_at < now() - interval '1 hour'),
      'success_rate', (SELECT round(100.0 * count(*) FILTER (WHERE status = 'charged') / nullif(count(*) FILTER (WHERE status IN ('charged', 'failed', 'needs_customer')), 0), 1) FROM c),
      'median_seconds', (SELECT round(percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM finished_at - claimed_at))::numeric, 1)
                         FROM c WHERE status = 'charged' AND finished_at IS NOT NULL AND claimed_at IS NOT NULL),
      'bills_failed', (SELECT count(*) FROM inv WHERE failed_once),
      'bills_recovered', (SELECT count(*) FROM inv WHERE failed_once AND paid),
      'amount_charged', (SELECT coalesce(sum(amount), 0) FROM c WHERE status = 'charged'),
      'refunded', (SELECT coalesce(sum(refunded_amount), 0) FROM c),
      'top_declines', coalesce((SELECT jsonb_agg(x ORDER BY x->>'n' DESC) FROM (
          SELECT jsonb_build_object('reason', coalesce(nullif(left(detail, 80), ''), 'No reason given'), 'n', count(*)) x
          FROM c WHERE status IN ('failed', 'needs_customer') GROUP BY coalesce(nullif(left(detail, 80), ''), 'No reason given')
          ORDER BY count(*) DESC LIMIT 5) t), '[]'::jsonb))
    INTO cards;

  -- Notices from the payment provider
  SELECT jsonb_build_object(
      'webhook_set', EXISTS (SELECT 1 FROM billing.gateway_hooks h WHERE h.tenant_id = p_tenant),
      'last_notice_at', (SELECT last_event_at FROM billing.gateway_hooks h WHERE h.tenant_id = p_tenant),
      'notices', count(*),
      'refunds', count(*) FILTER (WHERE e.kind = 'refunded'),
      'disputes_opened', count(*) FILTER (WHERE e.kind = 'dispute_opened'),
      'disputes_lost', count(*) FILTER (WHERE e.kind = 'dispute_lost'),
      'disputes_won', count(*) FILTER (WHERE e.kind = 'dispute_won'),
      'not_booked', count(*) FILTER (WHERE e.kind IN ('refunded', 'dispute_lost') AND e.credit_note_id IS NULL AND e.post_error IS NOT NULL))
    INTO notices
    FROM billing.charge_events e WHERE e.tenant_id = p_tenant AND e.created_at >= since;

  -- Subscription events to the company's own webhooks
  SELECT jsonb_build_object(
      'sent', count(*),
      'delivered', count(*) FILTER (WHERE d.status = 'delivered'),
      'failed', count(*) FILTER (WHERE d.status = 'failed'),
      'waiting', count(*) FILTER (WHERE d.status IN ('pending', 'sending')),
      'median_delay_seconds', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM d.finished_at - d.created_at))
                              FILTER (WHERE d.status = 'delivered' AND d.finished_at IS NOT NULL))::numeric, 1),
      'retried', count(*) FILTER (WHERE d.attempts > 1))
    INTO hooks
    FROM integrations.deliveries d
    WHERE d.tenant_id = p_tenant AND d.event LIKE 'subscription.%' AND d.created_at >= (since AT TIME ZONE 'UTC');

  -- Usage
  SELECT jsonb_build_object(
      'records', count(*),
      'from_api', count(*) FILTER (WHERE u.external_id IS NOT NULL),
      'prepaid_units_used', coalesce(sum(u.prepaid_qty), 0),
      'unbilled_records', count(*) FILTER (WHERE u.invoice_id IS NULL))
    INTO usage
    FROM billing.usage u WHERE u.tenant_id = p_tenant AND u.recorded_at >= since;

  -- Emails to customers (trial ending, renewal, failed payment, plan change, card expiring)
  SELECT jsonb_build_object(
      'queued', count(*) FILTER (WHERE l.status = 'queued'),
      'skipped', count(*) FILTER (WHERE l.status = 'skipped'),
      'skip_reasons', coalesce((SELECT jsonb_agg(x) FROM (
          SELECT jsonb_build_object('reason', coalesce(reason, '—'), 'n', count(*)) x FROM billing.email_log
          WHERE tenant_id = p_tenant AND created_at >= since AND status = 'skipped' GROUP BY reason ORDER BY count(*) DESC LIMIT 3) t), '[]'::jsonb))
    INTO emails
    FROM billing.email_log l WHERE l.tenant_id = p_tenant AND l.created_at >= since;

  RETURN jsonb_build_object('days', days, 'since', since, 'currency', accounting.base_currency(p_tenant),
    'runs', runs, 'cards', cards, 'notices', notices, 'webhooks', hooks, 'usage', usage, 'emails', emails);
END;
$$;

REVOKE ALL ON FUNCTION billing.billing_health(uuid, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION billing.billing_health(uuid, int) TO authenticated;
COMMIT;
