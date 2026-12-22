-- Undo 8961. Roll back 8963 and 8962 first. Documents go back to DN- and GR-; lots and serials already made keep their numbers.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
select pg_temp.unpatch('procure.receive(uuid,uuid,jsonb)'::regprocedure, $a$  PERFORM inventory.auto_serials_for_receipt(p_tenant, saved);
$a$, '');
select pg_temp.unpatch('inventory.receive_with_lots(uuid,uuid,jsonb)'::regprocedure, $a$  p_data := inventory.fill_auto_lots(p_tenant, po, p_data);
$a$, '');
do $$
declare r record;
begin
  for r in select pg_get_functiondef(p.oid) as def from pg_proc p join pg_language l on l.oid = p.prolang
    where l.lanname in ('plpgsql', 'sql') and p.prokind = 'f' and p.prosrc ~ 'inventory\.doc_ref\([A-Za-z_.]+, ''(GR|DN)''' and p.proname <> 'doc_ref' loop
    execute regexp_replace(regexp_replace(r.def, 'inventory\.doc_ref\([A-Za-z_.]+, ''GR'', ([A-Za-z_.]+)\)', 'procure.ref(''GR'', \1)', 'g'),
      'inventory\.doc_ref\([A-Za-z_.]+, ''DN'', ([A-Za-z_.]+)\)', 'revenue.dn_ref(\1)', 'g');
  end loop;
end $$;
drop function if exists inventory.auto_serials_for_receipt(uuid, uuid), inventory.generate_serials(uuid, uuid, uuid, int, uuid),
  inventory.fill_auto_lots(uuid, accounting.purchase_orders, jsonb), inventory.next_auto_numbers(uuid, text, int), inventory.doc_ref(uuid, text, int);
drop table if exists inventory.auto_counters;
drop index if exists inventory.idx_lots_tenant_number;
