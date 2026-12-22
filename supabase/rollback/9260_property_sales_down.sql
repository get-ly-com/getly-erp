-- Undo 9260. Run the 9262 rollback first, then 9261, then this one. Deletes all listings, buyers, viewings, offers and deals: export them before running this.
do $$ declare f record; begin
  if to_regclass('accounting.property_management') is not null or to_regclass('crm.property_collections') is not null then raise exception 'Run the 9262 and 9261 rollbacks first'; end if;
  for f in select p.oid::regprocedure sig from pg_proc p where p.pronamespace = 'crm'::regnamespace and p.proname ~ 'property' loop execute format('drop function if exists %s cascade', f.sig); end loop;
end $$;
drop table if exists crm.property_deal_shares, crm.property_deal_steps, crm.property_deals, crm.property_offers, crm.property_viewings, crm.property_requirements, crm.property_enquiries, crm.property_views, crm.property_price_changes, crm.property_listings, crm.property_sites;
