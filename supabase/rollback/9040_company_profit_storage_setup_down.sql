-- Undo 9040. Setup already copied into a company stays there; limits go back to 5 GB for everyone.
begin;
do $patch$
declare
  v_def text := pg_get_functiondef('docs.upload_start(uuid,text,bigint,uuid)'::regprocedure);
  v_new text := replace(v_def, 'PERFORM docs.space_check(p_tenant, p_size);', $t$IF docs.space_used(p_tenant) + p_size > 5368709120 THEN
    RAISE EXCEPTION 'Your company has used its 5 GB of file space. Move old files to Trash and empty it, or contact support.';
  END IF;$t$);
begin
  if v_new = v_def then raise exception 'docs.upload_start is not the version 9040 made'; end if;
  execute v_new;
end $patch$;
drop function core.setup_offer_decide(uuid, uuid, boolean), core.setup_offers(uuid);
drop function public.platform_setup_cancel(uuid), public.platform_setup_copies(), public.platform_setup_copy(uuid, uuid, text[], text), public.platform_setup_preview(uuid, uuid);
drop function core.setup_copy_run(uuid, uuid), core.setup_copy_sales(uuid, uuid, text[], uuid), core.setup_copy_roles(uuid, uuid, uuid), core.setup_copy_books(uuid, uuid, text[]);
drop function core.setup_source_ok(uuid, uuid), core.setup_counts(uuid), core.setup_parts();
drop table sysadmin.setup_copies;
drop function public.platform_storage_company_save(uuid, numeric, text), public.platform_storage_plan_save(text, numeric), public.platform_storage_plans();
drop function public.platform_company_profit(text), public.platform_unit_cost_save(text, numeric);
drop function docs.space_status(uuid), docs.space_check(uuid, bigint), docs.space_limit(uuid);
drop table sysadmin.storage_limits;
alter table sysadmin.plan_limits drop column max_storage_gb;
drop table platform.unit_costs;
notify pgrst, 'reload schema';
commit;
