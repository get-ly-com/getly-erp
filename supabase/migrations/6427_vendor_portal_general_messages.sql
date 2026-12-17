-- Gap-register items "Vendor onboarding workflows" and "Vendor communication automation"
-- (Procurement/Vendor Management, LOW priority each), wave 13.
--
-- What already exists, live, checked in full before writing this:
--   accounting.vendors                    -- vendor master record (name/email/phone/address/tax_number).
--   grc.vendor_profiles                   -- risk profile per vendor (criticality, data_access, tier,
--                                             owner, review cadence); status is 'active'/'offboarded'.
--   grc.vendor_templates/vendor_template_questions/vendor_assessments/vendor_answers
--                                          -- due-diligence questionnaires a tenant can send a vendor
--                                             through a token link (grc.vendor_assessments.method = 'portal'),
--                                             scored and rated on completion.
--   grc.vendor_evidence + grc.vendor_compliance_requirements/_status/_flags (migration 6371)
--                                          -- the document checklist (incl. W-9, NDA, insurance, SOC2,
--                                             DPA, pen test) a vendor tier is required to hold, with
--                                             missing/expiring/expired flagging.
--   grc.screenings                        -- sanctions/PEP/KYC screening register, vendor_id FK.
--   grc.vendor_notify / grc.vendor_risk_alerts()
--                                          -- already-live cron-callable automation that notifies
--                                             INTERNAL staff (crm.notifications) of a review due, an
--                                             evidence document expiring, or an overdue remediation
--                                             action.
--   accounting.vendor_portal_tokens/_submissions/_messages (migration 6341) + supplier-portal.js
--                                          -- a vendor-facing self-service portal: issue a time-limited
--                                             token, the vendor can view bills/payments, submit an
--                                             invoice for review, and exchange messages -- but every
--                                             vendor_portal_messages row is tied to one accounting.bills
--                                             row (bill_id NOT NULL, and both read/write RPCs require an
--                                             existing bill for that vendor).
--
-- Together these already cover "vendor onboarding workflows" in substance: collect vendor details
-- (accounting.vendors), risk-profile and due-diligence questionnaire (grc.vendor_profiles +
-- vendor_assessments, sendable to the vendor by portal token), KYC/sanctions screening
-- (grc.screenings), and a required-document checklist (grc.vendor_compliance_requirements/_status)
-- before a vendor is relied on. No new table is added here for onboarding: a parallel vendor/
-- onboarding-state table would just duplicate grc.vendor_profiles.status and the compliance
-- checklist that already exist.
--
-- What is genuinely missing, and closed narrowly here: every vendor-facing message today requires
-- an existing bill (accounting.vendor_portal_messages.bill_id NOT NULL; both
-- vendor_portal_messages_list and vendor_portal_messages_post raise "Bill not found" with no bill).
-- grc.vendor_notify's automation only ever reaches internal staff, never the vendor. So there is no
-- way at all to message a vendor -- onboarding decision, a document going missing/expiring, a risk
-- assessment due -- before their first bill exists, or about anything that isn't a bill. This
-- migration reuses accounting.vendor_portal_messages exactly as instructed (no parallel table):
--   1. Makes bill_id nullable, so a thread can exist with no bill.
--   2. Adds two new, additive RPCs (the existing vendor_portal_messages_list/_post are untouched):
--      accounting.vendor_portal_messages_list_general / _post_general, which operate on bill_id IS
--      NULL rows only -- a single running "general" thread per vendor, scoped by vendor_id instead
--      of bill_id. The internal side needs no new RPC: the existing RLS insert/select policies on
--      vendor_portal_messages (owner/admin/accountant write, any member read) already allow a
--      bill_id-less row through PostgREST once the column accepts NULL.
--
-- RLS roles are owner, admin, accountant, viewer only, matching the table's existing policies
-- (unchanged here). No AI/ML; deterministic only.
--
-- Additive only. NOT APPLIED. Live database apply needs the founder's yes.
-- Undo: drop function accounting.vendor_portal_messages_post_general(text, text);
--       drop function accounting.vendor_portal_messages_list_general(text);
--       alter table accounting.vendor_portal_messages alter column bill_id set not null;
--       -- (only safe once any bill_id IS NULL rows added by this feature are removed first)

ALTER TABLE accounting.vendor_portal_messages ALTER COLUMN bill_id DROP NOT NULL;

COMMENT ON COLUMN accounting.vendor_portal_messages.bill_id IS
  'The bill this message is about, or NULL for a general (not bill-specific) message in the vendor''s one running general thread. See vendor_portal_messages_list_general / _post_general.';

-- Vendor-facing: the general thread for the vendor this token belongs to (bill_id IS NULL rows only).
CREATE OR REPLACE FUNCTION accounting.vendor_portal_messages_list_general(p_token_hash text)
RETURNS TABLE (id uuid, author_type text, body text, created_at timestamptz)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE a RECORD;
BEGIN
  SELECT * INTO a FROM accounting._vendor_portal_auth(p_token_hash);
  RETURN QUERY SELECT m.id, m.author_type, m.body, m.created_at
    FROM accounting.vendor_portal_messages m
    WHERE m.tenant_id = a.tenant_id AND m.vendor_id = a.vendor_id AND m.bill_id IS NULL
    ORDER BY m.created_at;
END;
$function$;

REVOKE ALL ON FUNCTION accounting.vendor_portal_messages_list_general(text) FROM public;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_messages_list_general(text) TO anon;

-- Vendor-facing: post to that same general thread.
CREATE OR REPLACE FUNCTION accounting.vendor_portal_messages_post_general(p_token_hash text, p_body text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  a RECORD;
  v_id UUID;
BEGIN
  SELECT * INTO a FROM accounting._vendor_portal_auth(p_token_hash);
  IF length(trim(both from coalesce(p_body, ''))) < 1 OR length(trim(both from coalesce(p_body, ''))) > 2000 THEN
    RAISE EXCEPTION 'Message must be 1 to 2,000 characters' USING ERRCODE = 'P0001';
  END IF;
  INSERT INTO accounting.vendor_portal_messages (tenant_id, bill_id, vendor_id, token_id, author_type, body)
  VALUES (a.tenant_id, NULL, a.vendor_id, a.token_id, 'vendor', p_body)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

REVOKE ALL ON FUNCTION accounting.vendor_portal_messages_post_general(text, text) FROM public;
GRANT EXECUTE ON FUNCTION accounting.vendor_portal_messages_post_general(text, text) TO anon;

COMMENT ON FUNCTION accounting.vendor_portal_messages_list_general(text) IS
  'Vendor-portal (token-authed) read of the vendor''s one general message thread (bill_id IS NULL). Closes the "Vendor communication automation" gap register item: messaging a vendor no longer requires an existing bill.';
COMMENT ON FUNCTION accounting.vendor_portal_messages_post_general(text, text) IS
  'Vendor-portal (token-authed) write to the vendor''s one general message thread (bill_id IS NULL).';

NOTIFY pgrst, 'reload schema';
