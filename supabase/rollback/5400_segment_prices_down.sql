-- Undo 5400: drop prices by customer group; put Check back's price check back to the 5204 version (re-run its cb_prices).
drop function if exists analytics.segment_group_create(uuid, text, text, text);
drop function if exists analytics.segment_price_apply(uuid, uuid, uuid, numeric, text);
drop function if exists analytics.segment_price_advice(uuid, text);
drop function if exists analytics.seg_members(uuid, text);
-- planning.cb_prices (5400 version) uses price_lines_c: re-run the cb_prices block of 5204_check_back.sql before this line.
drop function if exists analytics.price_lines_c(uuid);
alter table analytics.price_changes drop column if exists group_id;
notify pgrst, 'reload schema';
