-- Undo 8963. Roll back the screens first. The record of which delivery emails were queued is lost.
create or replace function pg_temp.unpatch(p_fn regprocedure, p_find text, p_old text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(p_fn); n int;
begin
  n := (length(d) - length(replace(d, p_find, ''))) / length(p_find);
  if n <> 1 then raise exception '%: expected the text once, found it % times. Undo the later change first', p_fn, n; end if;
  execute replace(d, p_find, p_old);
end $$;
select pg_temp.unpatch('inventory.drop_ship_ship(uuid,uuid,jsonb)'::regprocedure, $a$  PERFORM inventory.delivery_email_try(v_dn);
$a$, '');
drop trigger if exists zz_delivery_email on revenue.deliveries;
drop function if exists inventory.delivery_extras(uuid), inventory.on_delivery_out(), inventory.delivery_email_try(uuid), inventory.delivery_email_queue(uuid), inventory.stock_document(uuid, text, uuid),
  inventory.place_lines(uuid), inventory.delivery_sign(uuid, uuid, text, text), inventory.movement_summary(uuid, date, date, uuid, uuid);
drop table if exists inventory.delivery_emails;
