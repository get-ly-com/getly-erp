-- Undo 9262. Payout entries stay in the books, so the entry source 'owner_payout' and account 5250 stay too.
do $$
begin
  execute replace(pg_get_functiondef('crm.merge_contacts(uuid,uuid,uuid)'::regprocedure), '  PERFORM crm.property_move_contact(p_tenant, p_keep, p_drop);' || chr(10), '');
end $$;
drop function if exists crm.property_move_contact(uuid, uuid, uuid);
drop function if exists accounting.review_rental_lease(uuid, uuid, numeric, date, text), accounting.reverse_property_owner_payout(uuid, uuid), accounting.pay_property_owner(uuid, uuid, numeric, date, uuid, text), accounting.remove_property_owner_cost(uuid, uuid),
  accounting.add_property_owner_cost(uuid, uuid, date, text, numeric), accounting.save_property_owner(uuid, uuid, jsonb), accounting.get_property_owner_statement(uuid, uuid, date, date), accounting.property_owners_overview(uuid),
  accounting.property_owner_lines(uuid), accounting.property_payout_account(uuid);
drop table if exists accounting.rental_rent_reviews, accounting.property_owner_payouts, accounting.property_owner_costs, accounting.property_owner_fees, accounting.property_management;
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    delete from sysadmin.module_calls where schema_name = 'accounting' and kind = 'f' and name in ('property_owners_overview', 'get_property_owner_statement', 'save_property_owner', 'add_property_owner_cost', 'remove_property_owner_cost', 'pay_property_owner', 'reverse_property_owner_payout', 'review_rental_lease');
  end if;
end $$;
