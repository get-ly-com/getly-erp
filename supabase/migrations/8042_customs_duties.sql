-- 8042 Customs duties.
--
-- A company's own tariff list (goods code + country of import -> duty %, import VAT %, duty-free threshold, and an
-- optional lower duty % for goods from trade-deal countries), and import entries worked out from it:
--   customs value = goods value + freight + insurance (the usual CIF basis)
--   duty          = 0 when the customs value is at or under the duty-free threshold,
--                   otherwise customs value x (preferential % when the origin is on the trade-deal list, else duty %)
--   import VAT    = (customs value + duty) x import VAT %
-- Every entry stores the reason in plain words. Rates come from the company's own list (the tariff is theirs to keep
-- current, see 8044 for rate change notices). Rules only, no AI. Needs 8040.

create table if not exists accounting.customs_tariffs (
  id                 uuid primary key default gen_random_uuid(),
  tenant_id          uuid not null references public.tenants(id) on delete cascade,
  hs_code            text not null check (hs_code ~ '^[0-9]{4,10}$'),
  import_country     text not null check (import_country ~ '^[A-Z]{2}$'),
  description        text check (description is null or length(description) <= 200),
  duty_rate          numeric not null default 0 check (duty_rate between 0 and 1000),
  vat_rate           numeric not null default 0 check (vat_rate between 0 and 100),
  duty_free_upto     numeric not null default 0 check (duty_free_upto >= 0),
  pref_rate          numeric check (pref_rate is null or pref_rate between 0 and 1000),
  pref_origins       text[] not null default '{}',
  updated_at         timestamptz not null default now(),
  unique (tenant_id, hs_code, import_country)
);

create table if not exists accounting.customs_entries (
  id              uuid primary key default gen_random_uuid(),
  tenant_id       uuid not null references public.tenants(id) on delete cascade,
  tariff_id       uuid references accounting.customs_tariffs(id) on delete set null,
  reference       text check (reference is null or length(reference) <= 80),
  entry_date      date not null default current_date,
  hs_code         text not null,
  origin_country  text not null check (origin_country ~ '^[A-Z]{2}$'),
  import_country  text not null check (import_country ~ '^[A-Z]{2}$'),
  goods_value     numeric not null check (goods_value >= 0),
  freight         numeric not null default 0 check (freight >= 0),
  insurance       numeric not null default 0 check (insurance >= 0),
  customs_value   numeric not null,
  duty_rate_used  numeric not null,
  duty            numeric not null,
  import_vat      numeric not null,
  why             text not null,
  created_by      uuid references auth.users(id) on delete set null,
  created_at      timestamptz not null default now()
);
create index if not exists ix_customs_entries_tenant on accounting.customs_entries (tenant_id, entry_date desc);

alter table accounting.customs_tariffs enable row level security;
alter table accounting.customs_entries enable row level security;
revoke all on accounting.customs_tariffs, accounting.customs_entries from public, anon, authenticated;
grant select on accounting.customs_tariffs, accounting.customs_entries to authenticated;
drop policy if exists customs_tariffs_read on accounting.customs_tariffs;
create policy customs_tariffs_read on accounting.customs_tariffs for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = customs_tariffs.tenant_id and m.user_id = (select auth.uid())));
drop policy if exists customs_entries_read on accounting.customs_entries;
create policy customs_entries_read on accounting.customs_entries for select to authenticated
  using (exists (select 1 from public.tenant_members m where m.tenant_id = customs_entries.tenant_id and m.user_id = (select auth.uid())));

-- Work out duty and import VAT. Read only; used by the estimate button and by saving an entry.
create or replace function accounting.customs_estimate(p_tenant uuid, p_hs text, p_origin text, p_import text,
                                                       p_goods numeric, p_freight numeric default 0, p_insurance numeric default 0)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare t accounting.customs_tariffs; v_cv numeric; v_rate numeric; v_duty numeric; v_vat numeric; v_why text; v_pref boolean;
begin
  perform accounting.tc8040_role(p_tenant, false);
  if coalesce(p_goods, -1) < 0 or coalesce(p_freight, 0) < 0 or coalesce(p_insurance, 0) < 0 then
    raise exception 'Amounts cannot be negative' using errcode = '22023';
  end if;
  -- exact code first, then the longest saved code that the entered code starts with (e.g. 8471 covers 847130)
  select * into t from accounting.customs_tariffs c
   where c.tenant_id = p_tenant and c.import_country = upper(p_import) and p_hs like c.hs_code || '%'
   order by length(c.hs_code) desc limit 1;
  if t.id is null then
    return jsonb_build_object('found', false, 'why', 'No tariff saved for goods code ' || p_hs || ' into ' || upper(p_import) || '. Add it to your tariff list first.');
  end if;
  v_cv := p_goods + coalesce(p_freight, 0) + coalesce(p_insurance, 0);
  v_pref := t.pref_rate is not null and upper(p_origin) = any (t.pref_origins);
  v_rate := case when v_pref then t.pref_rate else t.duty_rate end;
  if v_cv <= t.duty_free_upto then
    v_duty := 0;
    v_why := 'Customs value ' || round(v_cv, 2) || ' is at or under the duty-free limit of ' || t.duty_free_upto || ', so no duty.';
  else
    v_duty := round(v_cv * v_rate / 100, 2);
    v_why := 'Customs value ' || round(v_cv, 2) || ' (goods + freight + insurance) x ' || v_rate || '% '
             || case when v_pref then 'trade-deal rate because the goods come from ' || upper(p_origin) else 'standard duty' end
             || ' = ' || v_duty || '.';
  end if;
  v_vat := round((v_cv + v_duty) * t.vat_rate / 100, 2);
  v_why := v_why || ' Import VAT: (' || round(v_cv, 2) || ' + ' || v_duty || ') x ' || t.vat_rate || '% = ' || v_vat || '.'
           || case when t.hs_code <> p_hs then ' Matched saved code ' || t.hs_code || '.' else '' end;
  return jsonb_build_object('found', true, 'tariff_id', t.id, 'hs_code', t.hs_code, 'customs_value', round(v_cv, 2), 'duty_rate', v_rate,
                            'preferential', v_pref, 'duty', v_duty, 'import_vat', v_vat, 'landed_tax', v_duty + v_vat, 'why', v_why);
end $$;

create or replace function accounting.customs_save_entry(p_tenant uuid, p_reference text, p_date date, p_hs text, p_origin text, p_import text,
                                                         p_goods numeric, p_freight numeric default 0, p_insurance numeric default 0)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare e jsonb; v_id uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  e := accounting.customs_estimate(p_tenant, p_hs, p_origin, p_import, p_goods, p_freight, p_insurance);
  if not (e->>'found')::boolean then raise exception '%', e->>'why' using errcode = 'P0002'; end if;
  insert into accounting.customs_entries (tenant_id, tariff_id, reference, entry_date, hs_code, origin_country, import_country, goods_value,
                                          freight, insurance, customs_value, duty_rate_used, duty, import_vat, why, created_by)
  values (p_tenant, (e->>'tariff_id')::uuid, nullif(trim(p_reference), ''), coalesce(p_date, current_date), p_hs, upper(p_origin), upper(p_import),
          p_goods, coalesce(p_freight, 0), coalesce(p_insurance, 0), (e->>'customs_value')::numeric, (e->>'duty_rate')::numeric,
          (e->>'duty')::numeric, (e->>'import_vat')::numeric, e->>'why', (select auth.uid()))
  returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.customs_save_tariff(p_tenant uuid, p_tariff jsonb)
returns uuid language plpgsql volatile security definer set search_path to '' as $$
declare v_id uuid;
begin
  perform accounting.tc8040_role(p_tenant, true);
  insert into accounting.customs_tariffs (tenant_id, hs_code, import_country, description, duty_rate, vat_rate, duty_free_upto, pref_rate, pref_origins)
  values (p_tenant, regexp_replace(p_tariff->>'hs_code', '[^0-9]', '', 'g'), upper(trim(p_tariff->>'import_country')),
          nullif(trim(p_tariff->>'description'), ''), coalesce((p_tariff->>'duty_rate')::numeric, 0), coalesce((p_tariff->>'vat_rate')::numeric, 0),
          coalesce((p_tariff->>'duty_free_upto')::numeric, 0), nullif(p_tariff->>'pref_rate', '')::numeric,
          coalesce((select array_agg(distinct upper(trim(x))) from jsonb_array_elements_text(coalesce(p_tariff->'pref_origins', '[]'::jsonb)) x
                     where upper(trim(x)) ~ '^[A-Z]{2}$'), '{}'))
  on conflict (tenant_id, hs_code, import_country) do update set
    description = excluded.description, duty_rate = excluded.duty_rate, vat_rate = excluded.vat_rate,
    duty_free_upto = excluded.duty_free_upto, pref_rate = excluded.pref_rate, pref_origins = excluded.pref_origins, updated_at = now()
  returning id into v_id;
  return v_id;
end $$;

create or replace function accounting.customs_delete_tariff(p_tenant uuid, p_tariff uuid)
returns void language plpgsql volatile security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, true);
  delete from accounting.customs_tariffs where id = p_tariff and tenant_id = p_tenant;
end $$;

create or replace function accounting.customs_overview(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.tc8040_role(p_tenant, false);
  return jsonb_build_object(
    'tariffs', coalesce((select jsonb_agg(to_jsonb(t) - 'tenant_id' order by t.import_country, t.hs_code) from accounting.customs_tariffs t where t.tenant_id = p_tenant), '[]'::jsonb),
    'entries', coalesce((select jsonb_agg(to_jsonb(e) - 'tenant_id' order by e.entry_date desc, e.created_at desc)
                          from (select * from accounting.customs_entries where tenant_id = p_tenant order by entry_date desc, created_at desc limit 200) e), '[]'::jsonb),
    'totals', (select jsonb_build_object('entries', count(*), 'duty', coalesce(sum(duty), 0), 'import_vat', coalesce(sum(import_vat), 0))
                 from accounting.customs_entries where tenant_id = p_tenant and entry_date >= date_trunc('year', current_date)));
end $$;

revoke all on function accounting.customs_estimate(uuid, text, text, text, numeric, numeric, numeric) from public, anon;
revoke all on function accounting.customs_save_entry(uuid, text, date, text, text, text, numeric, numeric, numeric) from public, anon;
revoke all on function accounting.customs_save_tariff(uuid, jsonb) from public, anon;
revoke all on function accounting.customs_delete_tariff(uuid, uuid) from public, anon;
revoke all on function accounting.customs_overview(uuid) from public, anon;
grant execute on function accounting.customs_estimate(uuid, text, text, text, numeric, numeric, numeric) to authenticated;
grant execute on function accounting.customs_save_entry(uuid, text, date, text, text, text, numeric, numeric, numeric) to authenticated;
grant execute on function accounting.customs_save_tariff(uuid, jsonb) to authenticated;
grant execute on function accounting.customs_delete_tariff(uuid, uuid) to authenticated;
grant execute on function accounting.customs_overview(uuid) to authenticated;
