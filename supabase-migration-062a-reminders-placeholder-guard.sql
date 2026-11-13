-- Run after supabase-migration-062.
-- The example values from the setup instructions don't count as connected, so nothing is
-- queued (and nothing sent) until a real Resend key and sender address are saved in Vault.
CREATE OR REPLACE FUNCTION accounting.email_connected()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'resend_api_key'
                 AND decrypted_secret LIKE 're\_%' AND length(decrypted_secret) >= 20 AND decrypted_secret NOT ILIKE '%your%key%')
     AND EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'reminder_email_from'
                 AND decrypted_secret ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND decrypted_secret NOT ILIKE '%yourdomain.%' AND decrypted_secret NOT ILIKE '%your-real-domain.%');
$$;
REVOKE ALL ON FUNCTION accounting.email_connected() FROM public, anon, authenticated;
