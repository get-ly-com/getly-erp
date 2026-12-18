-- Undo 8476. Removes the knowledge base embed functions. Pages keep their embed placeholders (they then show nothing live).
drop function if exists docs.kb_embeds_resolve(uuid, jsonb), docs.kb_embed_search(uuid, text, text),
  docs.kb_embed_one(uuid, text, text, jsonb), docs.kb_embed_people(uuid, text, uuid), docs.kb_embed_chart(uuid, jsonb),
  docs.kb_embed_kpi(uuid, jsonb), docs.kb_embed_overdue(uuid, date), docs.kb_embed_cash(uuid, date), docs.kb_embed_sales(uuid, date),
  docs.kb_embed_project(uuid, uuid), docs.kb_embed_stock(uuid, uuid), docs.kb_embed_invoices(uuid, jsonb),
  docs.kb_embed_party(uuid, text, uuid), docs.kb_embed_denied(), docs.kb_embed_can(uuid, text, text), docs.kb_embed_uuid(text);
notify pgrst, 'reload schema';
