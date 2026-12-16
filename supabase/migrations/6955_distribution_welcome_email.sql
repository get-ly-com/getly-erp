-- 6955 Welcome email when a distributor becomes active (auto-approved on the apply page
-- or approved by a platform admin). Sent once (welcomed_at), from support@erpjoy.com via
-- Resend with the vault key, the same way platform emails go. Never blocks approval.

alter table distribution.distributors add column if not exists welcomed_at timestamptz;

create or replace function distribution._welcome() returns trigger
language plpgsql security definer set search_path = '' as $$
declare k text; v_tier record; v_body text;
begin
  if new.status <> 'active' or new.welcomed_at is not null then return new; end if;
  begin
    select decrypted_secret into k from vault.decrypted_secrets where name = 'resend_api_key' limit 1;
    if coalesce(k, '') = '' then
      insert into distribution.autopilot_log (action, subject_id, detail)
        values ('welcome_email_skipped', new.id, jsonb_build_object('reason', 'no email key'));
      return new;
    end if;
    select name, commission_pct, recurring_pct into v_tier from distribution.tiers where code = new.tier;
    v_body := 'Hello ' || coalesce(nullif(trim(new.contact_name), ''), new.company_name) || E',\n\n'
      || 'Welcome to the ErpJoy partner network. ' || new.company_name || ' is approved as a '
      || v_tier.name || '.' || E'\n\n'
      || 'You earn ' || v_tier.commission_pct || '% of each customer''s first-year fees'
      || case when v_tier.recurring_pct > 0 then ' and ' || v_tier.recurring_pct || '% every year after' else '' end
      || E'. Grow your sales to move up a tier and earn more.\n\n'
      || E'Sign in to your partner portal with this email address:\nhttps://app.erpjoy.com/partners/portal\n\n'
      || E'There you will see the leads we send you, register your own deals (each one is protected for you for 90 days) and track your commission.\n\n'
      || E'The ErpJoy team\nsupport@erpjoy.com';
    perform net.http_post(
      url := 'https://api.resend.com/emails',
      body := jsonb_build_object('from', '"ErpJoy Partners" <support@erpjoy.com>',
        'to', jsonb_build_array(new.email),
        'subject', 'Welcome to the ErpJoy partner network',
        'text', v_body),
      headers := jsonb_build_object('Authorization', 'Bearer ' || k, 'Content-Type', 'application/json'),
      timeout_milliseconds := 8000);
    new.welcomed_at := now();
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('welcome_email_sent', new.id, jsonb_build_object('tier', new.tier));
  exception when others then
    insert into distribution.autopilot_log (action, subject_id, detail)
      values ('welcome_email_error', new.id, jsonb_build_object('error', sqlerrm));
  end;
  return new;
end $$;

drop trigger if exists distribution_welcome on distribution.distributors;
create trigger distribution_welcome before insert or update of status on distribution.distributors
  for each row execute function distribution._welcome();
