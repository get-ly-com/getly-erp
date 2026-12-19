-- 8685: Access reviews, finished.
--
-- Fixes: "Revoke" in a review removed custom roles but left the base role, so a revoked admin stayed an admin.
-- Now a revoke also drops the base role to viewer (an owner is never revoked here; only an owner can revoke an admin).
-- Adds: due date, scope (everyone | admins only | admins and anyone with sensitive access), a named reviewer
-- (for example a manager), repeat every N days, overdue bell alerts, and a daily sweep that starts the repeat.
-- Old calls with only (p_tenant, p_name) keep working: the new arguments have defaults.

alter table access.reviews
  add column if not exists due_at date,
  add column if not exists scope text not null default 'all',
  add column if not exists reviewer_id uuid,
  add column if not exists repeat_days int,
  add column if not exists repeated_at timestamptz;
do $$ begin
  alter table access.reviews add constraint reviews_scope_chk check (scope in ('all', 'admins', 'sensitive'));
exception when duplicate_object then null; end $$;
do $$ begin
  alter table access.reviews add constraint reviews_repeat_chk check (repeat_days is null or repeat_days between 30 and 365);
exception when duplicate_object then null; end $$;

-- Build a review and its lines. No auth checks here: callers check. p_by may be null only for the daily sweep.
create or replace function access.review_create(p_tenant uuid, p_name text, p_scope text, p_due date,
                                                p_reviewer uuid, p_repeat int, p_by uuid)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_n int;
begin
  insert into access.reviews (tenant_id, name, created_by, scope, due_at, reviewer_id, repeat_days)
  values (p_tenant, coalesce(nullif(trim(p_name), ''), 'Access review ' || to_char(now(), 'YYYY-MM')), p_by, p_scope, p_due, p_reviewer, p_repeat)
  returning id into v_id;
  insert into access.review_lines (review_id, user_id, snapshot)
  select v_id, x.user_id, x.snapshot
    from (select m.user_id, m.role,
            jsonb_build_object('base_role', m.role,
              'roles', (select coalesce(jsonb_agg(r.name), '[]'::jsonb) from access.member_roles mr join access.roles r on r.id = mr.role_id
                         where mr.tenant_id = p_tenant and mr.user_id = m.user_id),
              'allowed', (select count(*) from access.effective(p_tenant, m.user_id) e where e.allowed),
              'sensitive', (select count(*) from access.effective(p_tenant, m.user_id) e join access.permissions p on p.key = e.perm_key
                             where e.allowed and p.sensitive)) as snapshot
            from public.tenant_members m where m.tenant_id = p_tenant) x
   where p_scope = 'all'
      or (p_scope = 'admins' and x.role in ('owner', 'admin'))
      or (p_scope = 'sensitive' and (x.role in ('owner', 'admin') or (x.snapshot ->> 'sensitive')::int > 0));
  get diagnostics v_n = row_count;
  if v_n = 0 then raise exception 'Nobody matches this scope'; end if;
  if p_reviewer is not null then
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    values (p_tenant, p_reviewer, 'You were asked to review access',
            'Open the access review and keep or revoke each person' || case when p_due is not null then ' by ' || to_char(p_due, 'YYYY-MM-DD') else '' end || '.',
            '/dashboard/access', 'review-assigned:' || v_id)
    on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
  end if;
  if (select auth.uid()) is not null then
    perform access.log(p_tenant, 'review_started', null, null, jsonb_build_object('id', v_id, 'scope', p_scope, 'due', p_due, 'reviewer', p_reviewer));
  end if;
  return v_id;
end $$;

drop function if exists public.access_start_review(uuid, text);
create or replace function public.access_start_review(p_tenant uuid, p_name text, p_scope text default 'all',
    p_due date default null, p_reviewer uuid default null, p_repeat int default null)
returns uuid language plpgsql security definer set search_path to '' as $$
begin
  perform access.require_manager(p_tenant);
  if p_scope not in ('all', 'admins', 'sensitive') then raise exception 'Scope must be all, admins or sensitive'; end if;
  if p_due is not null and (p_due < current_date or p_due > current_date + 365) then raise exception 'Due date must be within the next year'; end if;
  if p_repeat is not null and p_repeat not between 30 and 365 then raise exception 'Repeat must be between 30 and 365 days'; end if;
  if p_reviewer is not null and access.base_role(p_tenant, p_reviewer) is null then raise exception 'The reviewer must be in this company'; end if;
  return access.review_create(p_tenant, p_name, p_scope, p_due, p_reviewer, p_repeat, (select auth.uid()));
end $$;

create or replace function public.access_review_decide(p_tenant uuid, p_review uuid, p_user uuid, p_decision text)
returns void language plpgsql security definer set search_path to '' as $$
declare v_me text := access.base_role(p_tenant, (select auth.uid())); rv access.reviews; v_target text; v_old text;
begin
  if v_me is null then raise exception 'Not found'; end if;
  if p_decision not in ('keep', 'revoke') then raise exception 'Use keep or revoke'; end if;
  if p_user = (select auth.uid()) then raise exception 'Someone else must review your own access'; end if;
  select * into rv from access.reviews where id = p_review and tenant_id = p_tenant and status = 'open';
  if not found then raise exception 'Not found'; end if;
  -- Who may decide: the named reviewer, an owner, or (when nobody is named) an owner or admin.
  if not (v_me = 'owner' or rv.reviewer_id = (select auth.uid()) or (rv.reviewer_id is null and v_me = 'admin')) then
    raise exception 'Only the named reviewer or an owner can decide on this review';
  end if;
  v_target := access.base_role(p_tenant, p_user);
  if p_decision = 'revoke' then
    if v_target = 'owner' then raise exception 'An owner cannot be revoked in a review'; end if;
    if v_target = 'admin' and v_me <> 'owner' then raise exception 'Only an owner can revoke an admin'; end if;
  end if;
  update access.review_lines l set decision = p_decision, decided_by = (select auth.uid()), decided_at = now()
   where l.review_id = p_review and l.user_id = p_user;
  if not found then raise exception 'Not found'; end if;
  if p_decision = 'revoke' then
    delete from access.member_roles where tenant_id = p_tenant and user_id = p_user;
    delete from access.overrides where tenant_id = p_tenant and user_id = p_user and effect = 'allow';
    if v_target is not null and v_target <> 'viewer' then
      v_old := v_target;
      update public.tenant_members set role = 'viewer' where tenant_id = p_tenant and user_id = p_user;
      insert into public.tenant_member_lifecycle_events (tenant_id, user_id, event_type, old_role, new_role, performed_by)
        values (p_tenant, p_user, 'role_changed', v_old, 'viewer', (select auth.uid()));
    end if;
  end if;
  if not exists (select 1 from access.review_lines where review_id = p_review and decision is null) then
    update access.reviews set status = 'closed', closed_at = now() where id = p_review;
  end if;
  perform access.log(p_tenant, 'review_' || p_decision, null, p_user, jsonb_build_object('review', p_review, 'was', v_target));
end $$;

-- Screen: due date, scope, reviewer and repeat for each review (managers).
create or replace function public.access_review_meta(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform access.require_manager(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'due_at', r.due_at, 'scope', r.scope, 'repeat_days', r.repeat_days,
            'reviewer', u.email, 'overdue', r.status = 'open' and r.due_at is not null and r.due_at < current_date) order by r.created_at desc)
       from (select * from access.reviews where tenant_id = p_tenant order by created_at desc limit 50) r
       left join auth.users u on u.id = r.reviewer_id), '[]'::jsonb);
end $$;

-- The named reviewer's own open reviews and lines (they may not be an admin).
create or replace function public.access_my_reviews(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  if access.base_role(p_tenant, (select auth.uid())) is null then raise exception 'Not found'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'due_at', r.due_at, 'scope', r.scope,
        'lines', (select coalesce(jsonb_agg(jsonb_build_object('user_id', l.user_id, 'email', u.email, 'snapshot', l.snapshot, 'decision', l.decision)
                                           order by u.email), '[]'::jsonb)
                    from access.review_lines l left join auth.users u on u.id = l.user_id where l.review_id = r.id)) order by r.created_at desc)
     from access.reviews r where r.tenant_id = p_tenant and r.status = 'open' and r.reviewer_id = (select auth.uid())), '[]'::jsonb);
end $$;

revoke all on function access.review_create(uuid, text, text, date, uuid, int, uuid),
  public.access_start_review(uuid, text, text, date, uuid, int), public.access_review_decide(uuid, uuid, uuid, text),
  public.access_review_meta(uuid), public.access_my_reviews(uuid) from public, anon;
grant execute on function public.access_start_review(uuid, text, text, date, uuid, int), public.access_review_decide(uuid, uuid, uuid, text),
  public.access_review_meta(uuid), public.access_my_reviews(uuid) to authenticated;

-- Daily: bell alert once for each overdue review; start the next review of a repeating one.
create or replace function access.review_sweep()
returns void language plpgsql security definer set search_path to '' as $$
declare r access.reviews; v_by uuid;
begin
  for r in select * from access.reviews where status = 'open' and due_at is not null and due_at < current_date loop
    insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key)
    select r.tenant_id, t.uid, left('Access review overdue: ' || r.name, 200),
           'This review was due on ' || to_char(r.due_at, 'YYYY-MM-DD') || '. Keep or revoke the people still waiting.',
           '/dashboard/access', 'review-overdue:' || r.id
      from (select r.reviewer_id as uid where r.reviewer_id is not null
            union select m.user_id from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner') t
    on conflict (tenant_id, user_id, dedupe_key) where dedupe_key is not null do nothing;
  end loop;
  for r in select * from access.reviews where status = 'closed' and repeat_days is not null and repeated_at is null
             and closed_at + make_interval(days => repeat_days) <= now() loop
    v_by := coalesce((select m.user_id from public.tenant_members m where m.tenant_id = r.tenant_id and m.user_id = r.created_by and m.role in ('owner', 'admin')),
                     (select m.user_id from public.tenant_members m where m.tenant_id = r.tenant_id and m.role = 'owner' order by m.created_at limit 1));
    begin
      perform access.review_create(r.tenant_id, regexp_replace(r.name, ' - repeat .*$', '') || ' - repeat ' || to_char(now(), 'YYYY-MM-DD'),
                                   r.scope, case when r.due_at is not null then current_date + greatest(r.due_at - r.created_at::date, 7) end,
                                   case when r.reviewer_id is not null and access.base_role(r.tenant_id, r.reviewer_id) is not null then r.reviewer_id end,
                                   r.repeat_days, v_by);
    exception when others then null;   -- a company with nobody left in scope just skips this round
    end;
    update access.reviews set repeated_at = now() where id = r.id;
  end loop;
end $$;
revoke all on function access.review_sweep() from public, anon, authenticated;
select cron.schedule('access-review-sweep', '41 7 * * *', 'select access.review_sweep()')
 where not exists (select 1 from cron.job where jobname = 'access-review-sweep');
