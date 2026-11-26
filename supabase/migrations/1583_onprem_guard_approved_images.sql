-- 1583: Get-ly approves each built confidential-VM image (its SEV-SNP measurement) per install. Once an install has
-- approved images, only those get the code key; a new approved image replaces the pinned one (upgrades).
create table if not exists guard.approved_images (
  install_id text not null,
  measurement text not null check (measurement ~ '^[0-9a-f]{96}$'),
  added_by uuid,
  added_at timestamptz not null default now(),
  primary key (install_id, measurement)
);
alter table guard.approved_images enable row level security;

create or replace function public.platform_guard_approve_image(p_install text, p_measurement text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  if p_install !~ '^[a-z0-9-]{8,64}$' then raise exception 'Install id looks wrong'; end if;
  if lower(p_measurement) !~ '^[0-9a-f]{96}$' then raise exception 'Measurement must be 96 hex characters'; end if;
  insert into guard.approved_images (install_id, measurement, added_by) values (p_install, lower(p_measurement), auth.uid())
  on conflict do nothing;
  perform sysadmin.log('guard_image_approved', null, null, jsonb_build_object('install', p_install, 'measurement', lower(p_measurement)));
end $$;

create or replace function public.platform_guard_images()
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform sysadmin.require_admin();
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.added_at desc) from guard.approved_images a), '[]'::jsonb);
end $$;

create or replace function public.guard_checkin(p_key text, p_install text, p_customer text, p_watermark text, p_pub text,
  p_release text, p_fp text, p_ip text, p_nonce text, p_attest jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r guard.installs; m text; has_list boolean; listed boolean;
begin
  perform einvoice.require_server(p_key, null);
  delete from guard.nonces where at < now() - interval '1 hour';
  insert into guard.nonces (nonce) values (p_nonce) on conflict do nothing;
  if not found then return jsonb_build_object('ok', false, 'reason', 'replay'); end if;

  select * into r from guard.installs where id = p_install;
  if r.id is null then
    insert into guard.installs (id, customer, watermark, install_pub, release_hash, fingerprint, last_ip)
    values (p_install, p_customer, p_watermark, p_pub, p_release, p_fp, p_ip) returning * into r;
    insert into guard.events (install_id, layer, kind, severity, detail, ip)
    values (p_install, 6, 'first_checkin', 'info', jsonb_build_object('fingerprint', p_fp), p_ip);
  end if;

  if r.install_pub <> p_pub or r.watermark <> p_watermark then
    perform guard.record(p_install, 7, 'identity_mismatch', 'critical', jsonb_build_object('release', p_release), p_ip);
    return jsonb_build_object('ok', false, 'reason', 'identity');
  end if;
  if r.fingerprint is not null and r.fingerprint <> p_fp then
    perform guard.record(p_install, 9, 'machine_changed', 'critical', jsonb_build_object('expected', r.fingerprint, 'got', p_fp), p_ip);
    return jsonb_build_object('ok', false, 'reason', 'machine');
  end if;

  -- Layer 2: the server already checked the AMD signature; here the image and chip are checked and pinned
  if p_attest is not null and r.status = 'active' then
    m := p_attest->>'measurement';
    select exists (select 1 from guard.approved_images where install_id = p_install),
           exists (select 1 from guard.approved_images where install_id = p_install and measurement = m)
      into has_list, listed;
    if has_list and not listed then
      perform guard.record(p_install, 2, 'measurement_not_approved', 'critical', jsonb_build_object('got', m), p_ip);
      return jsonb_build_object('ok', false, 'reason', 'measurement');
    elsif r.chip_id is not null and r.chip_id <> p_attest->>'chip_id' then
      perform guard.record(p_install, 2, 'chip_changed', 'critical', jsonb_build_object('expected', r.chip_id, 'got', p_attest->>'chip_id'), p_ip);
      return jsonb_build_object('ok', false, 'reason', 'chip');
    elsif r.measurement is null or (listed and r.measurement <> m) then
      update guard.installs set measurement = m, chip_id = p_attest->>'chip_id', cvm_product = p_attest->>'product' where id = p_install;
      insert into guard.events (install_id, layer, kind, severity, detail, ip) values (p_install, 2, 'cvm_pinned', 'info', p_attest, p_ip);
    elsif r.measurement <> m then
      perform guard.record(p_install, 2, 'measurement_changed', 'critical', jsonb_build_object('expected', r.measurement, 'got', m), p_ip);
      return jsonb_build_object('ok', false, 'reason', 'measurement');
    end if;
  end if;

  update guard.installs set last_seen = now(), last_ip = p_ip, release_hash = p_release, silent_alerted = false
   where id = p_install;
  if r.silent_alerted then
    insert into guard.events (install_id, layer, kind, severity, detail, ip) values (p_install, 10, 'back_online', 'info', '{}', p_ip);
  end if;
  return jsonb_build_object('ok', r.status = 'active', 'status', r.status, 'reason', case when r.status = 'active' then null else r.status end,
    'checkin_minutes', r.checkin_minutes, 'grace_hours', r.grace_hours);
end $$;

revoke execute on function public.platform_guard_approve_image(text, text), public.platform_guard_images() from public, anon;
grant execute on function public.platform_guard_approve_image(text, text), public.platform_guard_images() to authenticated;
