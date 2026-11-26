-- 1141: Partner apps showed ZATCA and Shopify as "Coming soon" although both work today.
-- Both need a setup step from the company, so they become "Needs setup" with a link to their screen.
-- Slack and Plaid are built but need Get-ly's own platform keys (SLACK_*, PLAID_*), which are not set,
-- so they stay "Coming soon" with a line saying exactly that.

UPDATE market.apps SET status = 'needs_setup',
  setup_path = '/saas/accounting/e-invoicing', setup_label = 'Open e-invoicing',
  needs = 'Your ZATCA onboarding (a CSID from the Fatoora portal)',
  details = 'Simplified and standard tax invoices with the QR code, signed and cleared or reported to ZATCA. The go-live steps walk you through onboarding.'
WHERE key = 'zatca';

UPDATE market.apps SET status = 'needs_setup',
  setup_path = '/saas/integrations/connectors', setup_label = 'Open connectors',
  needs = 'A Shopify custom app made in your Shopify admin',
  details = 'Connect your store with your own Shopify app, then import orders, customers and products. New orders since the last import show on the connector.'
WHERE key = 'shopify';

UPDATE market.apps SET
  details = 'Built, and switched on as soon as Get-ly''s Slack app is registered. Until then, a Zapier step can forward any webhook to Slack.'
WHERE key = 'slack';

UPDATE market.apps SET
  details = 'Built, and switched on as soon as Get-ly''s Plaid account is live. Until then, upload your bank statements in Accounting -> Bank feeds.'
WHERE key = 'plaid';
