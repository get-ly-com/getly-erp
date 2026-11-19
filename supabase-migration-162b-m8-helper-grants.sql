-- APPLIED 2026-11-11 with owner approval: close internal SECURITY DEFINER helpers
-- that are executable by PUBLIC (so by anon and every signed-in user of any company).
-- None are called from the frontend or from any non-definer function (checked 2026-11-11).
--   spend.system_account   -> anyone can insert accounts into any company's chart of accounts
--   spend.category_named   -> anyone can create/reactivate expense categories in any company
--   spend.notify           -> anyone can push in-app notifications (with links) to any member
--   spend.person_name      -> leaks employee names by id
--   spend.money_text / open_date / advances_account / card_account -> leak settings, can create accounts
--   marketing.segment_people -> returns contacts of any company with no membership check (PII)
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY[
    'spend.system_account(uuid,text,text,text)','spend.category_named(uuid,text)',
    'spend.notify(uuid,uuid,text,text,text,text)','spend.person_name(uuid)',
    'spend.money_text(uuid,numeric)','spend.open_date(uuid,date)',
    'spend.advances_account(uuid)','spend.card_account(uuid,uuid)',
    'marketing.segment_people(uuid,jsonb)'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', f);
  END LOOP;
END $$;
NOTIFY pgrst, 'reload schema';
