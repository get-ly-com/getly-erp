-- 8455: link website chat visitors to their page views (visitor tracking, migration 8453).
-- The chat box on a company's website is an iframe, so it can't read the host page's ej_vid visitor id itself. The
-- embed snippet now passes it as ?vid=, and after a chat starts the chat page posts it with the conversation's secret
-- token to /api/chat/visitor, which calls marketing.crm_chat_visitor with the messaging server key. The token proves
-- the caller owns that conversation; an id is only saved once and never replaced.
-- Linking happens in the database, so the chatbot service is unchanged:
--   * a conversation gets a contact (chat.match_contact by email, chat.link_contact by staff)   -> link the visitor
--   * a lead made from a chat (chat.make_lead) is converted to a contact                         -> link the visitor
-- crm.track_identify never moves a visitor already linked to a different contact (8453).
-- Undo: drop trigger chat_visitor_link on chat.conversations; drop trigger chat_visitor_lead on crm.leads;
--       drop function chat.visitor_link_trg(), crm.chat_lead_visitor_trg(), marketing.crm_chat_visitor(text,text,text,text);
--       alter table chat.conversations drop column visitor_id;

ALTER TABLE chat.conversations ADD COLUMN IF NOT EXISTS visitor_id TEXT
  CHECK (visitor_id IS NULL OR visitor_id ~ '^[A-Za-z0-9_-]{16,64}$');
CREATE INDEX IF NOT EXISTS chat_conversations_visitor ON chat.conversations (tenant_id, visitor_id) WHERE visitor_id IS NOT NULL;

-- Saves the visitor id on the caller's own conversation. Server key (messaging, "marketing." scope) + chat token.
CREATE OR REPLACE FUNCTION marketing.crm_chat_visitor(p_key TEXT, p_chat_key TEXT, p_token TEXT, p_visitor TEXT)
RETURNS BOOLEAN LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE v_convo chat.conversations;
BEGIN
  PERFORM analytics.check_key(p_key);
  IF p_visitor IS NULL OR p_visitor !~ '^[A-Za-z0-9_-]{16,64}$' OR p_token IS NULL OR p_token !~ '^[0-9a-f]{64}$' THEN
    RETURN false;
  END IF;
  SELECT c.* INTO v_convo FROM chat.conversations c JOIN chat.settings s ON s.tenant_id = c.tenant_id
   WHERE c.token = p_token AND s.public_key = p_chat_key AND s.enabled;
  IF NOT FOUND OR v_convo.visitor_id IS NOT NULL THEN RETURN false; END IF;
  UPDATE chat.conversations SET visitor_id = p_visitor WHERE id = v_convo.id;   -- fires chat_visitor_link
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION marketing.crm_chat_visitor(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION marketing.crm_chat_visitor(TEXT, TEXT, TEXT, TEXT) TO anon, authenticated, service_role;

-- Conversation has both a visitor id and a contact: link them
CREATE OR REPLACE FUNCTION chat.visitor_link_trg()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF NEW.visitor_id IS NOT NULL AND NEW.contact_id IS NOT NULL THEN
    BEGIN
      PERFORM crm.track_identify(NEW.tenant_id, NEW.visitor_id, NEW.contact_id);
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'chat visitor link skipped for conversation %: %', NEW.id, SQLERRM;  -- never block the chat
    END;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION chat.visitor_link_trg() FROM PUBLIC;
DROP TRIGGER IF EXISTS chat_visitor_link ON chat.conversations;
CREATE TRIGGER chat_visitor_link AFTER INSERT OR UPDATE OF contact_id, visitor_id ON chat.conversations
  FOR EACH ROW EXECUTE FUNCTION chat.visitor_link_trg();

-- A chat lead converted to a contact: link the visitors of that lead's chats
CREATE OR REPLACE FUNCTION crm.chat_lead_visitor_trg()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE r RECORD;
BEGIN
  IF NEW.converted_contact_id IS NOT NULL AND OLD.converted_contact_id IS DISTINCT FROM NEW.converted_contact_id THEN
    FOR r IN SELECT DISTINCT c.visitor_id FROM chat.conversations c
              WHERE c.tenant_id = NEW.tenant_id AND c.lead_id = NEW.id AND c.visitor_id IS NOT NULL LIMIT 20 LOOP
      BEGIN
        PERFORM crm.track_identify(NEW.tenant_id, r.visitor_id, NEW.converted_contact_id);
      EXCEPTION WHEN OTHERS THEN
        RAISE WARNING 'chat lead visitor link skipped for lead %: %', NEW.id, SQLERRM;
      END;
    END LOOP;
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION crm.chat_lead_visitor_trg() FROM PUBLIC;
DROP TRIGGER IF EXISTS chat_visitor_lead ON crm.leads;
CREATE TRIGGER chat_visitor_lead AFTER UPDATE OF converted_contact_id ON crm.leads
  FOR EACH ROW EXECUTE FUNCTION crm.chat_lead_visitor_trg();
