-- Undo 9290: the four purchasing calls are open to every plan again
do $$ begin
  if to_regclass('sysadmin.module_calls') is not null then
    delete from sysadmin.module_calls where kind = 'f' and (schema_name, name) in (
      ('accounting', 'save_purchase_order_full'), ('accounting', 'decide_purchase_order_signed'),
      ('accounting', 'supplier_email_send'), ('procure', 'save_order_limits'));
  end if;
end $$;
