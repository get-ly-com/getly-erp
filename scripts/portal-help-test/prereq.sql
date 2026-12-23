-- Throwaway local Postgres only, after scripts/links-test/prereq.sql: portal people with ids and previews, email and alerts
drop function marketing.portal_who(text); drop table marketing.portal_users;
alter table marketing.portal_settings add column key text default 'k';
create table marketing.portal_users (id uuid primary key, tok text, tenant_id uuid, kind text, customer_id uuid, name text, email text, status text default 'active', preview boolean default false);
create function marketing.portal_who(p_session text) returns table (w_user uuid, w_tenant uuid, w_kind text, w_customer uuid, w_name text, w_email text, w_preview boolean) language plpgsql security definer as $$ begin
  return query select u.id, u.tenant_id, u.kind, u.customer_id, u.name, u.email, u.preview or p_session like '%-preview' from marketing.portal_users u where u.tok = replace(p_session, '-preview', '');
  if not found then raise exception 'Please sign in again' using errcode = '28000'; end if; end $$;
create function marketing.portal_url(p text) returns text language sql as $$ select 'https://app.test/portal?c=' || p $$;
create function marketing.company_name(p uuid) returns text language sql security definer as $$ select name from public.tenants where id = p $$;
create function marketing.first_name(p text) returns text language sql as $$ select split_part(p, ' ', 1) $$;
create function marketing.esc(p text) returns text language sql as $$ select replace(replace(replace(replace(p, '&', '&amp;'), '<', '&lt;'), '>', '&gt;'), '"', '&quot;') $$;
create table marketing.sends (tenant_id uuid, kind text, channel text, address text, name text, subject text, text_body text, html text, created_by uuid);
create table crm.notifications (tenant_id uuid, user_id uuid, title text, body text, link text, dedupe_key text, unique (tenant_id, user_id, dedupe_key));
create function revenue.notify(p_tenant uuid, p_users uuid[], p_title text, p_body text, p_link text, p_dedupe text) returns void language sql security definer as $$
  insert into crm.notifications select p_tenant, u, p_title, p_body, p_link, p_dedupe from unnest(p_users) u on conflict do nothing $$;
