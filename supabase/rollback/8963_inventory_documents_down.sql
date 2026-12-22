-- Undo 8963. Roll back the screens first. The record of which delivery emails were queued is lost.
drop trigger if exists zz_delivery_email on revenue.deliveries;
drop function if exists inventory.delivery_extras(uuid), inventory.on_delivery_out(), inventory.delivery_email_queue(uuid), inventory.stock_document(uuid, text, uuid),
  inventory.place_lines(uuid), inventory.delivery_sign(uuid, uuid, text, text), inventory.movement_summary(uuid, date, date, uuid, uuid);
drop table if exists inventory.delivery_emails;
