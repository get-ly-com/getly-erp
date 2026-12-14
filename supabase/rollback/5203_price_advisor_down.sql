-- Undo 5203: drop the price advisor functions and the price change log.
drop function if exists analytics.price_apply(uuid, uuid, numeric, text);
drop function if exists analytics.price_advice(uuid, numeric);
drop function if exists analytics.price_costs(uuid);
drop function if exists analytics.price_lines(uuid);
drop function if exists analytics.price_fmt(numeric, text);
drop table if exists analytics.price_changes;
notify pgrst, 'reload schema';
