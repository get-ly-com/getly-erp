-- 9290 Free-plan locks for the purchasing calls added in 9160, 9161 and 9162, which were left out of sysadmin.module_calls.
-- A call that isn't listed is open to every plan (see 9180). Each one gets the modules of the screens that use it:
-- orders live in Accounting, order limits in Inventory's Buying rules, and supplier emails go out from both.
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    insert into sysadmin.module_calls (schema_name, name, kind, modules) values
      ('accounting', 'save_purchase_order_full', 'f', '{accounting,finance}'),
      ('accounting', 'decide_purchase_order_signed', 'f', '{accounting,finance}'),
      ('accounting', 'supplier_email_send', 'f', '{accounting,finance,inventory,spend}'),
      ('procure', 'save_order_limits', 'f', '{inventory,spend}')
    on conflict (schema_name, name, kind) do update set modules = excluded.modules;
  end if;
end $$;
