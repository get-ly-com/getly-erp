-- Temporary access links promise that a guest can't delete, void or approve anything. 8810 refuses that by the name of
-- the function being called, which missed the ones that take the action as a value (crm.bulk_update 'delete',
-- accounting.bulk_bills 'approve') and the ones that move things to Trash. This guards the records themselves, whichever
-- function gets there. Everyone who isn't a guest is unaffected: the functions below answer straight away for them.
-- One transaction: a table that is busy for 3 seconds stops all of it, and nothing is left half done.
begin;
set local lock_timeout = '3s';

create or replace function temp_access.keep_record()
returns trigger language plpgsql security definer set search_path to '' as $$
begin
  if not temp_access.not_guest() then
    raise exception '%', coalesce(tg_argv[0], 'Temporary access can''t delete anything') using errcode = 'PT403';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
revoke all on function temp_access.keep_record() from public, anon, authenticated;

do $$
declare t text;
begin
  foreach t in array array['crm.contacts', 'crm.companies', 'crm.leads', 'crm.deals', 'docs.documents', 'docs.folders', 'docs.kb_pages',
    'docs.kb_comments', 'docs.kb_tasks', 'docs.sheets', 'scheduler.fn_condolences', 'accounting.bank_lines'] loop
    continue when to_regclass(t) is null;
    execute format('create or replace trigger a0_temp_access_keep before delete on %s for each row execute function temp_access.keep_record()', t);
  end loop;
  -- Trash: putting something in is refused, taking it out again is not
  foreach t in array array['docs.documents', 'docs.folders', 'docs.kb_pages', 'docs.kb_comments', 'docs.sheets'] loop
    continue when to_regclass(t) is null;
    execute format('create or replace trigger a0_temp_access_trash before update of deleted_at on %s for each row
      when (old.deleted_at is null and new.deleted_at is not null) execute function temp_access.keep_record()', t);
  end loop;
  foreach t in array array['accounting.invoices', 'accounting.bills'] loop
    execute format('create or replace trigger a0_temp_access_void before update of status on %s for each row
      when (old.status <> ''void'' and new.status = ''void'') execute function temp_access.keep_record(''Temporary access can''''t void anything'')', t);
  end loop;
end $$;
create or replace trigger a0_temp_access_approve before update of status on accounting.bills for each row
  when (old.status = 'draft' and new.status not in ('draft', 'void')) execute function temp_access.keep_record('Temporary access can''t approve anything');
do $$ begin
  if to_regclass('field.lg_freight_bills') is not null then
    create or replace trigger a0_temp_access_approve before update of status on field.lg_freight_bills for each row
      when (old.status is distinct from 'approved' and new.status = 'approved') execute function temp_access.keep_record('Temporary access can''t approve anything');
  end if;
end $$;

-- Approvals named "decide" (leave, expenses, orders, bills) count as editing in the permission rules, so they are refused by
-- name. So are moderating condolences, and running recurring bills: that approves some, and a refusal half way would leave them as drafts.
-- The line goes into the live guard as it stands, so nothing added to it since 8810 is lost.
do $$
declare v_def text := replace(pg_get_functiondef('temp_access.guard(text, jsonb)'::regprocedure), chr(13), ''); v_new text;
  v_after constant text := $q$    -- Screens that tidy up when somebody looks: $q$;
begin
  if strpos(v_def, '(approve|decide)') > 0 then return; end if;
  v_new := replace(v_def, v_after, replace($q$    if f.changes and (v_name ~ '(^|_)(approve|decide)(_|$)' or v_name in ('fn_condolence_moderate', 'run_recurring_bills')) then
      raise exception 'Temporary access can''t approve anything' using errcode = 'PT403';
    end if;
$q$, chr(13), '') || v_after);
  if v_new = v_def then raise exception 'temp_access.guard has changed: add the approve rule by hand'; end if;
  execute v_new;
end $$;
commit;
