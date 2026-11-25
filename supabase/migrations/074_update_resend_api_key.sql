-- Update Resend API key in vault
-- This migration updates the resend_api_key secret with the production key

BEGIN;

UPDATE vault.secrets
SET secret = 'REDACTED_ROTATE_THIS_KEY'
WHERE name = 'resend_api_key';

COMMIT;
