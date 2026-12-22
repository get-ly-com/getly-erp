-- Undo 9261. Website settings and enquiries belong to 9260 and stay.
drop function if exists public.property_private_answer(text, uuid, text, text), public.property_private_open(text), crm.property_collection_by_link(text), public.property_site_enquire(text, int, jsonb), public.property_site_listing(text, int), public.property_site_home(text),
  crm.get_property_site(uuid), crm.save_property_site(uuid, jsonb), crm.property_collections_overview(uuid), crm.create_property_collection(uuid, jsonb), crm.stop_property_collection(uuid, uuid),
  crm.property_on_site(crm.property_listings), crm.property_shown(crm.property_listings), crm.property_site_company(uuid);
drop table if exists crm.property_collection_homes, crm.property_collections;
