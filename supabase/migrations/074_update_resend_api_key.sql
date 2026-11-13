-- Update Resend API key in vault
-- This migration updates the resend_api_key secret with the production key

BEGIN;

UPDATE vault.secrets
SET secret = 're_LkUkLMqq_Q3ybgP6ZGFhfUWcSaB6XsCgg'
WHERE name = 'resend_api_key';

COMMIT;
