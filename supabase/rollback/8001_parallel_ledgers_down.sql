drop function if exists analytics.gl8001_trial_balance(uuid, date);
drop function if exists analytics.gl8001_delete_adjustment(uuid, uuid);
drop function if exists analytics.gl8001_add_adjustment(uuid, uuid, date, uuid, uuid, numeric, text);
drop function if exists analytics.gl8001_save_book(uuid, uuid, text, text, text, text, boolean);
drop function if exists analytics.gl8001_need_manager(uuid);
drop table if exists accounting.gl_book_adjustments;
drop table if exists accounting.gl_books;
