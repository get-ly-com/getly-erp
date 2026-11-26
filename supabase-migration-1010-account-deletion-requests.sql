-- 1010: "Delete my account" requests (Google Play and the App Store require one inside the app and on a web page)
-- Anyone can ask from https://get-ly.com/delete-account/ (by email) or from Settings in the app (signed in).
-- Nothing is deleted straight away: we email a one-time link to the account's address. Opening it and pressing
-- "Yes, delete my account" files a deletion request in Get-ly's own privacy register (grc.dsar_requests, migration 132)
-- under the GETLY AI company, due in 30 days, and tells its owners. Get-ly staff then carry it out from
-- Governance > Privacy requests, the same way any company handles a deletion request.
-- The web form always answers the same thing, so it never reveals whether an email has an account.
-- Limits: 3 links per email per day, 300 per hour in total. Links last 24 hours; only a hash of each is stored.

CREATE TABLE grc.account_deletion_requests (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email TEXT NOT NULL,
  user_id UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  source TEXT NOT NULL CHECK (source IN ('app', 'web')),
  token_hash TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'confirmed')),
  dsar_id UUID REFERENCES grc.dsar_requests(id) ON DELETE SET NULL,
  email_request_id BIGINT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  expires_at TIMESTAMPTZ NOT NULL,
  confirmed_at TIMESTAMPTZ
);
CREATE INDEX account_deletion_requests_email ON grc.account_deletion_requests (email, created_at);
CREATE INDEX account_deletion_requests_user ON grc.account_deletion_requests (user_id);
CREATE INDEX account_deletion_requests_dsar ON grc.account_deletion_requests (dsar_id);
ALTER TABLE grc.account_deletion_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON grc.account_deletion_requests FROM PUBLIC, anon, authenticated;

-- Get-ly's own company: requests about Get-ly accounts are Get-ly's to answer
CREATE FUNCTION grc.platform_privacy_tenant()
RETURNS UUID
LANGUAGE sql STABLE SET search_path = ''
AS $$ SELECT id FROM public.tenants WHERE id = '865f0186-bde5-40c4-9ca3-e53aa8f2e9f4'::uuid $$;

CREATE FUNCTION grc.account_deletion_email(p_to TEXT, p_subject TEXT, p_text TEXT)
RETURNS BIGINT
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE api_key TEXT; sender TEXT;
BEGIN
  SELECT decrypted_secret INTO api_key FROM vault.decrypted_secrets WHERE name = 'resend_api_key' LIMIT 1;
  SELECT decrypted_secret INTO sender FROM vault.decrypted_secrets WHERE name = 'reminder_email_from' LIMIT 1;
  IF api_key IS NULL OR sender IS NULL THEN RETURN NULL; END IF;
  RETURN net.http_post(url := 'https://api.resend.com/emails',
    body := jsonb_build_object('from', 'Get-ly <' || sender || '>', 'to', jsonb_build_array(p_to), 'subject', p_subject, 'text', p_text),
    headers := jsonb_build_object('Authorization', 'Bearer ' || api_key, 'Content-Type', 'application/json'), timeout_milliseconds := 8000);
END;
$$;

-- Starts a request: stores a hashed one-time link and emails it. Silent when there is no such account or a limit is hit.
CREATE FUNCTION grc.account_deletion_start(p_email TEXT, p_source TEXT)
RETURNS BOOLEAN
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  v_email TEXT := lower(btrim(coalesce(p_email, '')));
  v_user UUID;
  v_token TEXT;
  v_id UUID;
  v_link TEXT;
BEGIN
  IF length(v_email) > 254 OR v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'That email doesn''t look right'; END IF;
  IF p_source NOT IN ('app', 'web') THEN RAISE EXCEPTION 'Unknown source'; END IF;
  IF (SELECT count(*) FROM grc.account_deletion_requests WHERE email = v_email AND created_at > now() - interval '1 day') >= 3 THEN RETURN false; END IF;
  IF (SELECT count(*) FROM grc.account_deletion_requests WHERE created_at > now() - interval '1 hour') >= 300 THEN RETURN false; END IF;
  SELECT id INTO v_user FROM auth.users WHERE lower(email) = v_email AND deleted_at IS NULL LIMIT 1;
  IF v_user IS NULL THEN RETURN false; END IF;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  INSERT INTO grc.account_deletion_requests (email, user_id, source, token_hash, expires_at)
  VALUES (v_email, v_user, p_source, encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + interval '24 hours')
  RETURNING id INTO v_id;

  v_link := accounting.app_url() || '/delete-account/confirm?token=' || v_token;
  UPDATE grc.account_deletion_requests SET email_request_id = grc.account_deletion_email(v_email,
    'Confirm you want to delete your Get-ly account',
    'Someone asked to delete the Get-ly account for ' || v_email || '.' || chr(10) || chr(10) ||
    'If it was you, open this link within 24 hours and press "Yes, delete my account":' || chr(10) || v_link || chr(10) || chr(10) ||
    'Nothing is deleted until you confirm. If you did not ask for this, ignore this email and your account stays as it is.' || chr(10) || chr(10) ||
    'What happens next: https://get-ly.com/privacy/#delete' || chr(10) || 'Get-ly')
  WHERE id = v_id;
  RETURN true;
END;
$$;

-- Public web form (get-ly.com/delete-account). Same answer whether or not the account exists.
CREATE FUNCTION marketing.account_deletion_request(p_email TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM grc.account_deletion_start(p_email, 'web');
  RETURN json_build_object('ok', true);
END;
$$;

-- Signed in, from Settings in the app: the link goes to the signed-in account's own email
CREATE FUNCTION marketing.account_deletion_request_mine()
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE v_email TEXT;
BEGIN
  SELECT email INTO v_email FROM auth.users WHERE id = auth.uid();
  IF v_email IS NULL THEN RAISE EXCEPTION 'Sign in first' USING ERRCODE = '28000'; END IF;
  PERFORM grc.account_deletion_start(v_email, 'app');
  RETURN json_build_object('ok', true, 'email', v_email);
END;
$$;

-- The emailed link: files the deletion request in Get-ly's privacy register
CREATE FUNCTION marketing.account_deletion_confirm(p_token TEXT)
RETURNS JSON
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  r grc.account_deletion_requests;
  v_tenant UUID := grc.platform_privacy_tenant();
  v_owner UUID;
  v_name TEXT;
  v_companies TEXT;
  v_number INT;
  v_dsar UUID;
BEGIN
  IF coalesce(p_token, '') !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'This link isn''t complete. Open it straight from the email, or ask again at get-ly.com/delete-account.'; END IF;
  SELECT * INTO r FROM grc.account_deletion_requests WHERE token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'This link isn''t valid. Ask again at get-ly.com/delete-account.'; END IF;
  IF r.status = 'confirmed' THEN
    RETURN json_build_object('ok', true, 'already', true, 'number', (SELECT number FROM grc.dsar_requests WHERE id = r.dsar_id));
  END IF;
  IF r.expires_at < now() THEN RAISE EXCEPTION 'This link has expired. Ask again at get-ly.com/delete-account and use the new link within 24 hours.'; END IF;
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'We couldn''t file this right now. Email support@get-ly.com and we''ll handle it.'; END IF;

  SELECT coalesce(nullif(btrim(u.raw_user_meta_data->>'full_name'), ''), nullif(btrim(u.raw_user_meta_data->>'name'), ''), r.email)
  INTO v_name FROM auth.users u WHERE u.id = r.user_id;
  SELECT string_agg(format('%s (%s%s)', t.name, m.role,
      CASE WHEN m.role = 'owner' AND (SELECT count(*) FROM public.tenant_members o WHERE o.tenant_id = t.id AND o.role = 'owner') = 1 THEN ', only owner' ELSE '' END), '; ' ORDER BY t.name)
  INTO v_companies FROM public.tenant_members m JOIN public.tenants t ON t.id = m.tenant_id WHERE m.user_id = r.user_id;
  SELECT user_id INTO v_owner FROM public.tenant_members WHERE tenant_id = v_tenant AND role = 'owner' ORDER BY created_at LIMIT 1;

  PERFORM pg_advisory_xact_lock(hashtext('grc.dsar_requests:' || v_tenant::text));
  SELECT coalesce(max(number), 0) + 1 INTO v_number FROM grc.dsar_requests WHERE tenant_id = v_tenant;
  INSERT INTO grc.dsar_requests (tenant_id, number, person_name, person_email, request_type, law, details, received_on, due_on, owner_id)
  VALUES (v_tenant, v_number, left(coalesce(v_name, r.email), 200), r.email, 'deletion', 'other',
    left(format('Get-ly account deletion, asked from the %s on %s and confirmed from the email link on %s.%sUser id: %s.%sCompanies: %s.%sDelete the sign-in, profile and phone push tokens. A company where this person is the only owner must be handed over or closed first: ask them which. Keep invoices and tax records the law makes us keep, and tell them which ones.',
      CASE r.source WHEN 'app' THEN 'Get-ly app (Settings)' ELSE 'get-ly.com delete account page' END,
      to_char(r.created_at, 'Mon DD, YYYY'), to_char(now(), 'Mon DD, YYYY'), chr(10), coalesce(r.user_id::text, 'account no longer exists'), chr(10),
      coalesce(v_companies, 'none'), chr(10)), 4000),
    current_date, current_date + grc.dsar_days('other', false), v_owner)
  RETURNING id INTO v_dsar;
  PERFORM grc.dsar_log(v_tenant, v_dsar, 'created', 'Asked by the account holder and confirmed by email');
  UPDATE grc.account_deletion_requests SET status = 'confirmed', confirmed_at = now(), dsar_id = v_dsar WHERE id = r.id;

  -- Tell Get-ly's owners and admins (a notification also goes out as a push where they have it on)
  INSERT INTO crm.notifications (tenant_id, user_id, title, body, link, category, dedupe_key)
  SELECT v_tenant, m.user_id, format('Account deletion request #%s', v_number), left(r.email || ' confirmed they want their Get-ly account deleted. Due in 30 days.', 500),
    '/saas/governance/privacy', 'privacy', 'account-deletion-' || v_dsar
  FROM public.tenant_members m WHERE m.tenant_id = v_tenant AND m.role IN ('owner', 'admin');

  PERFORM grc.account_deletion_email(r.email, format('We got your request to delete your Get-ly account (#%s)', v_number),
    'Thanks. Your request to delete the Get-ly account for ' || r.email || ' is confirmed (reference #' || v_number || ').' || chr(10) || chr(10) ||
    'We will delete your account and personal data within 30 days and email you when it is done. If you own a company in Get-ly ' ||
    'and nobody else does, we will first ask whether to hand it over or close it. Some records, such as invoices, may have to be kept ' ||
    'for as long as tax law requires; we will tell you which.' || chr(10) || chr(10) ||
    'Changed your mind? Reply to support@get-ly.com before then.' || chr(10) || 'Get-ly');
  RETURN json_build_object('ok', true, 'already', false, 'number', v_number);
END;
$$;

REVOKE ALL ON FUNCTION grc.platform_privacy_tenant(), grc.account_deletion_email(TEXT, TEXT, TEXT), grc.account_deletion_start(TEXT, TEXT),
  marketing.account_deletion_request(TEXT), marketing.account_deletion_request_mine(), marketing.account_deletion_confirm(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION marketing.account_deletion_request(TEXT), marketing.account_deletion_confirm(TEXT) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION marketing.account_deletion_request_mine() TO authenticated;
