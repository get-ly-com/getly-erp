import sys,glob,os,re
os.chdir(r'D:/getly-restore/golive/supabase')
mode=sys.argv[1] if len(sys.argv)>1 else 'full'
files=sorted(f for f in os.listdir('migrations') if re.match(r'^(16[3-6]\d|1670|167[4-9])_',f))
keys=open(r'D:/getly-restore/golive-dryrun/keys.txt').read().split()
T='57ac5e69-0b2e-45da-98b1-fb99e77f1d74'; O='684da5d4-b128-4226-b8b8-e191b2544688'
out=["set local statement_timeout = 0;",
"""create temp table dr_f0 as select p.oid::regprocedure::text sig, md5(pg_get_functiondef(p.oid)) h, p.prorettype='trigger'::regtype trg,
 has_function_privilege('authenticated',p.oid,'execute') auth, pg_get_function_identity_arguments(p.oid) args
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname not in ('pg_catalog','information_schema','pg_toast') and n.nspname not like 'pg_temp%' and p.prokind='f';
create temp table dr_t0 as select c.oid::regclass::text t, c.relkind k from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname not in ('pg_catalog','information_schema','pg_toast') and n.nspname not like 'pg_temp%' and c.relkind in ('r','v','m','S','p');
create temp table dr_g0 as select tgrelid::regclass::text||'.'||tgname g, md5(pg_get_triggerdef(oid)) h from pg_trigger where not tgisinternal;
create temp table dr_c0 as select jobname, schedule, command from cron.job;
create temp table dr_r0 as select key from planning.agent_registry;
create temp table dr_res (k text, v jsonb);"""]
for f in files:
    out.append(f"-- ===== {f}\n"+open('migrations/'+f,encoding='utf-8').read()+chr(10))
klist=",".join("'"+k+"'" for k in keys)
out.append(f"""
create temp table dr_f1 as select p.oid::regprocedure::text sig, p.oid, md5(pg_get_functiondef(p.oid)) h, p.prorettype='trigger'::regtype trg,
 has_function_privilege('authenticated',p.oid,'execute') auth, pg_get_function_identity_arguments(p.oid) args, p.proargtypes::oid[] at
 from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname not in ('pg_catalog','information_schema','pg_toast') and n.nspname not like 'pg_temp%' and p.prokind='f';
insert into dr_res select 'new_functions', to_jsonb(count(*)) from dr_f1 where sig not in (select sig from dr_f0);
grant select, insert on dr_res to authenticated;
do $s$
declare k text; r jsonb; pid uuid; e text; fn record; n_ok int:=0; n_run int:=0; n_appr int:=0; fails jsonb:='[]'; ids uuid[]; noprop jsonb:='[]';
begin
  perform set_config('request.jwt.claims', json_build_object('sub','{O}','role','authenticated','aal','aal2')::text, true);
  perform set_config('request.jwt.claim.sub','{O}', true);
  -- each new (p_tenant uuid) function granted to authenticated
  for fn in select * from dr_f1 where sig not in (select sig from dr_f0) and not trg and auth and args = 'p_tenant uuid' loop
    begin
      execute 'set local role authenticated';
      execute format('select %s(%L::uuid)', regexp_replace(fn.sig,'\\(.*$',''), '{T}');
      execute 'reset role'; n_ok := n_ok+1;
    exception when others then e := sqlerrm; execute 'reset role'; fails := fails || jsonb_build_object('fn',fn.sig,'err',left(e,200));
    end;
  end loop;
  foreach k in array array[{klist}] loop
    begin
      execute 'set local role authenticated';
      r := to_jsonb(planning.run_agent('{T}'::uuid, k));
      execute 'reset role'; n_run := n_run+1;
    exception when others then e := sqlerrm; execute 'reset role'; fails := fails || jsonb_build_object('run',k,'err',left(e,200)); continue;
    end;
    select array_agg(id) into ids from planning.agent_proposals where tenant_id='{T}' and agent=k and status='pending' and created_at >= now();
    if ids is null then noprop := noprop || to_jsonb(k); continue; end if;
    begin
      execute 'set local role authenticated';
      perform planning.decide_agent('{T}'::uuid, ids[1], true, 'golive dry run', null);
      execute 'reset role'; n_appr := n_appr+1;
    exception when others then e := sqlerrm; execute 'reset role'; fails := fails || jsonb_build_object('approve',k,'err',left(e,200));
    end;
  end loop;
  insert into dr_res values ('smoke', jsonb_build_object('fn_ok',n_ok,'runs_ok',n_run,'approved',n_appr,'no_new_proposal',noprop,'fails',fails));
end $s$;
""")
if mode=='full':
    for f in reversed(files):
        r='rollback/'+f[:-4]+'_down.sql'
        out.append(f"-- ===== ROLLBACK {r}\n"+open(r,encoding='utf-8').read()+chr(10))
    out.append("""
insert into dr_res select 'fn_diff', coalesce(jsonb_agg(x),'[]') from (
 select jsonb_build_object('sig',coalesce(a.sig,b.sig),'what',case when a.sig is null then 'left behind' when b.sig is null then 'missing after rollback' else 'body changed' end) x
 from dr_f0 a full join (select sig,h from pg_proc p join pg_namespace n on n.oid=p.pronamespace cross join lateral (select p.oid::regprocedure::text sig, md5(pg_get_functiondef(p.oid)) h) z
   where n.nspname not in ('pg_catalog','information_schema','pg_toast') and n.nspname not like 'pg_temp%' and p.prokind='f') b on a.sig=b.sig
 where a.sig is null or b.sig is null or a.h<>b.h) q;
insert into dr_res select 'tbl_diff', coalesce(jsonb_agg(x),'[]') from (
 select coalesce(a.t,b.t)||case when a.t is null then ' left behind' else ' missing' end x from dr_t0 a full join
 (select c.oid::regclass::text t from pg_class c join pg_namespace n on n.oid=c.relnamespace where n.nspname not in ('pg_catalog','information_schema','pg_toast') and n.nspname not like 'pg_temp%' and c.relkind in ('r','v','m','S','p')) b on a.t=b.t
 where a.t is null or b.t is null) q;
insert into dr_res select 'trg_diff', coalesce(jsonb_agg(coalesce(a.g,b.g)),'[]') from dr_g0 a full join (select tgrelid::regclass::text||'.'||tgname g, md5(pg_get_triggerdef(oid)) h from pg_trigger where not tgisinternal) b on a.g=b.g where a.g is null or b.g is null or a.h<>b.h;
insert into dr_res select 'cron_diff', coalesce(jsonb_agg(coalesce(a.jobname,b.jobname)),'[]') from dr_c0 a full join cron.job b on a.jobname=b.jobname where a.jobname is null or b.jobname is null or a.command<>b.command;
insert into dr_res select 'registry_diff', coalesce(jsonb_agg(coalesce(a.key,b.key)),'[]') from dr_r0 a full join planning.agent_registry b on a.key=b.key where a.key is null or b.key is null;
""")
out.append("do $e$ begin raise exception 'DRYRUN %', (select jsonb_object_agg(k,v) from dr_res); end $e$;")
open(r'D:/getly-restore/golive-dryrun/dryrun_'+mode+'.sql','w',encoding='utf-8',newline=chr(10)).write(chr(10).join(out))
print(len(files),files[0],files[-1])
