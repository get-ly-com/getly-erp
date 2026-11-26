-- Migration 3187: Transaction Webhooks & Notifications

CREATE TABLE ai_commerce.webhook_subscriptions (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  company_id UUID NOT NULL REFERENCES public.companies(id) ON DELETE CASCADE,
  event_type TEXT NOT NULL,
  webhook_url TEXT NOT NULL,
  is_active BOOLEAN DEFAULT TRUE,
  retry_count INTEGER DEFAULT 3,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_webhook_company ON ai_commerce.webhook_subscriptions(company_id);
CREATE INDEX idx_webhook_event ON ai_commerce.webhook_subscriptions(event_type);

CREATE TABLE ai_commerce.webhook_deliveries (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  subscription_id UUID NOT NULL REFERENCES ai_commerce.webhook_subscriptions(id) ON DELETE CASCADE,
  event_data JSONB,
  delivery_status TEXT DEFAULT 'pending' CHECK (delivery_status IN ('pending', 'sent', 'failed')),
  response_code INTEGER,
  attempted_at TIMESTAMP,
  created_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_delivery_subscription ON ai_commerce.webhook_deliveries(subscription_id);
CREATE INDEX idx_delivery_status ON ai_commerce.webhook_deliveries(delivery_status);

CREATE TABLE ai_commerce.transaction_notifications (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_id UUID NOT NULL REFERENCES ai_commerce.autonomous_transactions(id) ON DELETE CASCADE,
  notification_type TEXT NOT NULL,
  recipients TEXT[] NOT NULL,
  message_template TEXT,
  sent_at TIMESTAMP
);

CREATE INDEX idx_notification_transaction ON ai_commerce.transaction_notifications(transaction_id);

ALTER TABLE ai_commerce.webhook_subscriptions ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.webhook_deliveries ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.transaction_notifications ENABLE ROW LEVEL SECURITY;

CREATE POLICY "webhooks_company_access" ON ai_commerce.webhook_subscriptions
  FOR ALL USING (
    company_id IN (
      SELECT id FROM public.companies
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );

CREATE POLICY "deliveries_via_subscription" ON ai_commerce.webhook_deliveries
  FOR ALL USING (
    subscription_id IN (
      SELECT id FROM ai_commerce.webhook_subscriptions
      WHERE company_id IN (
        SELECT id FROM public.companies
        WHERE tenant_id = auth.jwt() ->> 'tenant_id'
      )
    )
  );

CREATE POLICY "notifications_via_transaction" ON ai_commerce.transaction_notifications
  FOR ALL USING (
    transaction_id IN (
      SELECT id FROM ai_commerce.autonomous_transactions
      WHERE tenant_id = auth.jwt() ->> 'tenant_id'
    )
  );
