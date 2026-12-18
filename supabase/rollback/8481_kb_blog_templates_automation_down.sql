-- Undo 8481. Removes blog posts (kb_pages rows with kind 'blog'), space templates, automation rules and their logs.
-- Restores kb_templates_list, kb_template_save and kb_email_line to their 8470 / 8474 bodies.
-- The kind column is kept when another build (whiteboards, databases) also uses it; only 'blog' is taken out of its check.
select cron.unschedule('kb-blog-publish') where exists (select 1 from cron.job where jobname = 'kb-blog-publish');
select cron.unschedule('kb-rules-daily') where exists (select 1 from cron.job where jobname = 'kb-rules-daily');

drop trigger if exists kb_pages_rules on docs.kb_pages;
drop trigger if exists kb_comments_rules on docs.kb_comments;
drop trigger if exists kb_labels_rules on docs.kb_labels;
drop trigger if exists kb_inbox_email_more on docs.kb_inbox;
drop policy if exists kb_pages_hide_blog on docs.kb_pages;

drop function if exists
  docs.kb_blog_list(uuid, uuid, integer), docs.kb_blog_get(uuid, uuid), docs.kb_blog_save(uuid, uuid, jsonb),
  docs.kb_blog_delete(uuid, uuid), docs.kb_blog_like(uuid, uuid, boolean), docs.kb_space_watch(uuid, uuid, boolean),
  docs.kb_template_fill(uuid, uuid, uuid), docs.kb_space_templates_list(uuid), docs.kb_space_from_template(uuid, uuid, text, text),
  docs.kb_space_template_from_space(uuid, uuid, text, text), docs.kb_space_template_delete(uuid, uuid),
  docs.kb_rules_list(uuid), docs.kb_rule_save(uuid, uuid, jsonb), docs.kb_rule_manage(uuid, uuid, text),
  docs.kb_rule_runs_list(uuid, uuid, integer), docs.kb_chat_channels(uuid),
  docs.kb_rules_daily(), docs.kb_pages_rules(), docs.kb_comments_rules(), docs.kb_labels_rules(),
  docs.kb_rules_fire(uuid, text, uuid, jsonb), docs.kb_rule_act(docs.kb_rules, docs.kb_pages, jsonb),
  docs.kb_rule_people(docs.kb_rules, docs.kb_pages, jsonb, jsonb, jsonb), docs.kb_rule_matches(docs.kb_rules, docs.kb_pages, jsonb),
  docs.kb_blog_publish(uuid), docs.kb_blog_publish_due(), docs.kb_blog_json(docs.kb_pages, boolean),
  docs.kb_tpl_insert(uuid, uuid, uuid, jsonb, integer, integer), docs.kb_tpl_tree(jsonb, uuid),
  docs.kb_inbox_email_more(), docs.kb_space_editable(uuid, uuid), docs.kb_fill_vars(text, uuid, uuid),
  docs.kb_plain(text), docs.kb_html_esc(text);

drop table if exists docs.kb_rule_runs, docs.kb_rules, docs.kb_space_templates, docs.kb_post_likes, docs.kb_space_watches;

-- blog posts go (their comments, watches, inbox items and likes cascade)
delete from docs.kb_inbox where kind in ('blog', 'rule');
delete from docs.kb_pages where kind = 'blog';
alter table docs.kb_inbox drop constraint if exists kb_inbox_kind_check;
alter table docs.kb_inbox add constraint kb_inbox_kind_check
  check (kind in ('edit', 'comment', 'reply', 'mention', 'task', 'task_done', 'review'));

drop index if exists docs.kb_pages_blog_idx;
drop index if exists docs.kb_pages_blog_due_idx;
alter table docs.kb_pages drop constraint if exists kb_pages_blog_cover_check,
  drop column if exists blog_publish_at, drop column if exists blog_published_at, drop column if exists blog_cover;
alter table docs.kb_pages drop constraint if exists kb_pages_kind_check;
alter table docs.kb_pages add constraint kb_pages_kind_check check (kind in ('page', 'whiteboard', 'database'));
-- If no other build uses kind, drop it too:  alter table docs.kb_pages drop constraint kb_pages_kind_check, drop column kind;

alter table docs.kb_tasks drop column if exists overdue_fired_at;
delete from docs.kb_templates where tenant_id is null and name in ('Weekly update', 'Policy page');
alter table docs.kb_templates drop constraint if exists kb_templates_category_check, drop column if exists category;

create or replace function docs.kb_templates_list(p_tenant uuid)
returns json language plpgsql stable security definer set search_path to '' as $$
begin
  perform docs.require_member(p_tenant);
  return (select coalesce(json_agg(json_build_object('id', t.id, 'name', t.name, 'icon', t.icon, 'description', t.description,
      'body_html', t.body_html, 'built_in', t.tenant_id is null) order by t.tenant_id is null, lower(t.name)), '[]'::json)
    from docs.kb_templates t where t.tenant_id = p_tenant or t.tenant_id is null);
end;
$$;

create or replace function docs.kb_template_save(p_tenant uuid, p_template uuid, p_data jsonb)
returns json language plpgsql security definer set search_path to '' as $$
declare v_name text := btrim(coalesce(p_data->>'name', '')); v_id uuid;
begin
  perform docs.require_editor(p_tenant);
  if length(v_name) not between 1 and 80 then raise exception 'Give the template a name of up to 80 characters'; end if;
  if length(coalesce(p_data->>'body_html', '')) > 100000 then raise exception 'This template is too long'; end if;
  if p_template is null then
    if (select count(*) from docs.kb_templates where tenant_id = p_tenant) >= 200 then raise exception 'You can have up to 200 templates'; end if;
    insert into docs.kb_templates (tenant_id, name, icon, description, body_html, created_by)
    values (p_tenant, v_name, left(coalesce(p_data->>'icon', ''), 16), left(coalesce(p_data->>'description', ''), 300),
      coalesce(p_data->>'body_html', ''), auth.uid()) returning id into v_id;
  else
    update docs.kb_templates set name = v_name, icon = left(coalesce(p_data->>'icon', icon), 16),
      description = left(coalesce(p_data->>'description', description), 300), body_html = coalesce(p_data->>'body_html', body_html)
    where id = p_template and tenant_id = p_tenant returning id into v_id;
    if v_id is null then raise exception 'Built-in templates can''t be changed. Save a copy instead.'; end if;
  end if;
  return json_build_object('id', v_id);
end;
$$;

create or replace function docs.kb_email_line(i docs.kb_inbox)
returns text language sql stable security definer set search_path to '' as $$
  select case when i.kind = 'review' then 'A page you own is due for a review: "'
      || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"'
    else coalesce(docs.sop_person(i.actor_id), 'Someone') || ' '
    || case i.kind when 'edit' then 'changed' when 'comment' then 'commented on' when 'reply' then 'replied on'
         when 'mention' then 'mentioned you on' when 'task' then 'gave you a task on' else 'finished a task on' end
    || ' "' || coalesce((select p.title from docs.kb_pages p where p.id = i.page_id), 'a page') || '"' end;
$$;

revoke all on function docs.kb_email_line(docs.kb_inbox) from public, anon, authenticated;
revoke all on function docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb) from public, anon;
grant execute on function docs.kb_templates_list(uuid), docs.kb_template_save(uuid, uuid, jsonb) to authenticated;
