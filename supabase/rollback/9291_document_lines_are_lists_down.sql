-- Undo 9291. The repaired rows stay as empty lists: that is what they always meant.
alter table crm.quotes drop constraint if exists quotes_lines_are_a_list;
alter table revenue.quote_versions drop constraint if exists quote_versions_lines_are_a_list;
alter table accounting.proformas drop constraint if exists proformas_lines_are_a_list;
