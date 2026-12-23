-- The faults, before the change
load 'safeupdate';
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-00000000000a', false);
do $$ begin
  begin perform core.clone_company('00000000-0000-4000-8000-0000000000a1', 'Copy', null, null, '{departments}'); raise exception 'NOT REFUSED';
  exception when others then if sqlerrm !~ 'WHERE clause' then raise; end if; end;
  begin perform distribution.admin_save_settings('{"enabled": true}'); raise exception 'NOT REFUSED';
  exception when others then if sqlerrm !~ 'WHERE clause' then raise; end if; end;
  if to_regprocedure('hr.okr_overview(uuid, date)') is not null then raise exception 'already there'; end if;
  raise notice 'ok  faults reproduced';
end $$;
