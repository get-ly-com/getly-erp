-- 1582: on-premises guard, confidential VM layer. The server verifies an AMD SEV-SNP report before releasing the
-- code key; the database pins the VM image measurement and chip at first boot and refuses any change after.
alter table guard.installs add column if not exists measurement text;
alter table guard.installs add column if not exists chip_id text;
alter table guard.installs add column if not exists cvm_product text;

create table if not exists guard.vcek_cache (url text primary key, der text not null, at timestamptz not null default now());
alter table guard.vcek_cache enable row level security;

create or replace function public.guard_vcek_get(p_key text, p_url text)
returns text language plpgsql stable security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  return (select der from guard.vcek_cache where url = p_url);
end $$;

create or replace function public.guard_vcek_put(p_key text, p_url text, p_der text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  perform einvoice.require_server(p_key, null);
  if p_url !~ '^https://kdsintf\.amd\.com/' or length(p_der) > 8000 then raise exception 'bad certificate'; end if;
  insert into guard.vcek_cache (url, der) values (p_url, p_der) on conflict (url) do nothing;
end $$;

drop function if exists public.guard_checkin(text, text, text, text, text, text, text, text, text);
create or replace function public.guard_checkin(p_key text, p_install text, p_customer text, p_watermark text, p_pub text,
  p_release text, p_fp text, p_ip text, p_nonce text, p_attest jsonb default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r guard.installs;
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

  -- Layer 2: the server already checked the AMD signature; here the image and chip are pinned on first boot
  if p_attest is not null and r.status = 'active' then
    if r.measurement is null then
      update guard.installs set measurement = p_attest->>'measurement', chip_id = p_attest->>'chip_id', cvm_product = p_attest->>'product'
       where id = p_install;
      insert into guard.events (install_id, layer, kind, severity, detail, ip) values (p_install, 2, 'cvm_pinned', 'info', p_attest, p_ip);
    elsif r.measurement <> p_attest->>'measurement' then
      perform guard.record(p_install, 2, 'measurement_changed', 'critical', jsonb_build_object('expected', r.measurement, 'got', p_attest->>'measurement'), p_ip);
      return jsonb_build_object('ok', false, 'reason', 'measurement');
    elsif r.chip_id <> p_attest->>'chip_id' then
      perform guard.record(p_install, 2, 'chip_changed', 'critical', jsonb_build_object('expected', r.chip_id, 'got', p_attest->>'chip_id'), p_ip);
      return jsonb_build_object('ok', false, 'reason', 'chip');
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

revoke execute on function public.guard_checkin(text, text, text, text, text, text, text, text, text, jsonb),
  public.guard_vcek_get(text, text), public.guard_vcek_put(text, text, text) from public;
grant execute on function public.guard_checkin(text, text, text, text, text, text, text, text, text, jsonb),
  public.guard_vcek_get(text, text), public.guard_vcek_put(text, text, text) to anon, authenticated;
