drop function if exists accounting.cost_center_profit(uuid, date, date);
drop function if exists accounting.cc8060_rows(uuid, date, date);
drop function if exists accounting.cc8060_set_parent(uuid, uuid, uuid);
alter table accounting.cost_centers drop constraint if exists cost_centers_parent_not_self;
drop index if exists accounting.ix_cost_centers_parent;
alter table accounting.cost_centers drop column if exists parent_id;
