-- 8050 Report templates: regulatory and management report layouts, with this period against the one before.
--
-- A template is an ordered list of lines. Each line either adds up ledger accounts or adds up earlier lines:
--   account line  {"key","label","types":[account types],"side":"credit"|"debit","kind":"flow"|"balance",
--                  "match":[name words, any], "nomatch":[name words, none], "factor":0.5 (optional)}
--   total line    {"key","label","sum":["rev","-cos"]}   (a leading "-" subtracts)
--   "and_match":[words] narrows further (used by the plain-English report builder, 8051).
--   "base": true marks the line that "% of" is worked out against (normally sales).
-- Accounts are picked by their type and plain words in their name, so the rule behind every figure can be shown.
-- flow = movement between the dates (closing entries left out); balance = everything up to the end date.
-- Each run also works out the same-length period just before, the change, and flags big moves (variance).
-- Built-in templates only, read by everyone signed in. No AI: rules only. Report only: nothing is written.

create table if not exists accounting.fr_templates (
  key text primary key,
  kind text not null check (kind in ('regulatory', 'management')),
  title text not null,
  summary text not null,
  country text,
  lines jsonb not null,
  sort int not null default 100
);
alter table accounting.fr_templates enable row level security;
drop policy if exists fr_templates_read on accounting.fr_templates;
create policy fr_templates_read on accounting.fr_templates for select to authenticated using (true);
revoke all on accounting.fr_templates from anon, public;
grant select on accounting.fr_templates to authenticated;

-- Sum of ledger lines for one account rule. Internal: only the report functions below call it.
create or replace function accounting.fr_amount(p_tenant uuid, p_line jsonb, p_from date, p_to date)
returns numeric language sql stable security definer set search_path to '' as $$
  select round(coalesce(sum(case when p_line->>'side' = 'credit' then l.credit - l.debit else l.debit - l.credit end), 0)
               * coalesce((p_line->>'factor')::numeric, 1), 2)
    from accounting.journal_lines l
    join accounting.journal_entries e on e.id = l.entry_id
    join accounting.accounts a on a.id = l.account_id
   where l.tenant_id = p_tenant
     and a.type in (select jsonb_array_elements_text(p_line->'types'))
     and (p_line->'match' is null or exists (select 1 from jsonb_array_elements_text(p_line->'match') m
                                              where a.name ilike '%' || m || '%'))
     and (p_line->'nomatch' is null or not exists (select 1 from jsonb_array_elements_text(p_line->'nomatch') m
                                                    where a.name ilike '%' || m || '%'))
     and (p_line->'and_match' is null or exists (select 1 from jsonb_array_elements_text(p_line->'and_match') m
                                                  where a.name ilike '%' || m || '%'))
     and e.entry_date <= p_to
     and (coalesce(p_line->>'kind', 'flow') = 'balance'
          or (e.entry_date >= p_from and coalesce(e.source_type, '') <> 'closing'))
$$;
revoke all on function accounting.fr_amount(uuid, jsonb, date, date) from public, anon, authenticated;

-- Values for every line of a template over one period, as {"key": amount}.
create or replace function accounting.fr_values(p_tenant uuid, p_lines jsonb, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v jsonb := '{}'::jsonb; ln jsonb; t text; amt numeric;
begin
  for ln in select x from jsonb_array_elements(p_lines) x loop
    if ln ? 'sum' then
      amt := 0;
      for t in select jsonb_array_elements_text(ln->'sum') loop
        if left(t, 1) = '-' then amt := amt - coalesce((v->>substr(t, 2))::numeric, 0);
        else amt := amt + coalesce((v->>t)::numeric, 0); end if;
      end loop;
    else
      amt := accounting.fr_amount(p_tenant, ln, p_from, p_to);
    end if;
    v := v || jsonb_build_object(ln->>'key', amt);
  end loop;
  return v;
end $$;
revoke all on function accounting.fr_values(uuid, jsonb, date, date) from public, anon, authenticated;

-- Plain-English rule behind a line, for the Why? column.
create or replace function accounting.fr_rule_text(p_line jsonb)
returns text language sql immutable set search_path to '' as $$
  select case
    when p_line ? 'sum' then 'Adds up: ' || (select string_agg(case when left(s, 1) = '-' then 'minus ' || substr(s, 2) else s end, ', ')
                                              from jsonb_array_elements_text(p_line->'sum') s)
    else initcap(coalesce(p_line->>'kind', 'flow')) || ' of '
      || (select string_agg(s, ' and ') from jsonb_array_elements_text(p_line->'types') s) || ' accounts'
      || coalesce(' whose name has ' || (select string_agg('"' || s || '"', ' or ') from jsonb_array_elements_text(p_line->'match') s), '')
      || coalesce(', leaving out names with ' || (select string_agg('"' || s || '"', ' or ') from jsonb_array_elements_text(p_line->'nomatch') s), '')
      || coalesce(', counted at ' || round((p_line->>'factor')::numeric * 100) || '%', '')
  end
$$;

create or replace function accounting.fr_list_templates(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform accounting.require_member(p_tenant);
  return coalesce((select jsonb_agg(jsonb_build_object('key', key, 'kind', kind, 'title', title, 'summary', summary,
                   'country', country) order by sort, title) from accounting.fr_templates), '[]'::jsonb);
end $$;

-- Run a template: this period, the period before, change, % of the base line, and a flag on big moves.
create or replace function accounting.fr_run_template(p_tenant uuid, p_key text, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  t accounting.fr_templates;
  v_days int; v_pfrom date; v_pto date; cur jsonb; pri jsonb; base_key text; base_amt numeric;
begin
  perform accounting.require_member(p_tenant);
  if p_from is null or p_to is null or p_from > p_to then raise exception 'Choose a start date on or before the end date'; end if;
  if p_to - p_from > 3660 then raise exception 'Pick a period of ten years or less'; end if;
  select * into t from accounting.fr_templates where key = p_key;
  if not found then raise exception 'That report template does not exist'; end if;

  v_days := p_to - p_from + 1;
  v_pto := p_from - 1;
  v_pfrom := p_from - v_days;
  cur := accounting.fr_values(p_tenant, t.lines, p_from, p_to);
  pri := accounting.fr_values(p_tenant, t.lines, v_pfrom, v_pto);
  select x->>'key' into base_key from jsonb_array_elements(t.lines) x where (x->>'base')::boolean limit 1;
  base_amt := nullif((cur->>base_key)::numeric, 0);

  return jsonb_build_object(
    'key', t.key, 'title', t.title, 'kind', t.kind, 'summary', t.summary, 'country', t.country,
    'currency', accounting.base_currency(p_tenant),
    'from', p_from, 'to', p_to, 'prior_from', v_pfrom, 'prior_to', v_pto,
    'lines', (select jsonb_agg(jsonb_build_object(
        'key', x->>'key', 'label', x->>'label', 'total', x ? 'sum', 'kind', coalesce(x->>'kind', case when x ? 'sum' then null else 'flow' end),
        'amount', (cur->>(x->>'key'))::numeric, 'prior', (pri->>(x->>'key'))::numeric,
        'change', (cur->>(x->>'key'))::numeric - (pri->>(x->>'key'))::numeric,
        'change_pct', case when (pri->>(x->>'key'))::numeric <> 0
                           then round(100 * ((cur->>(x->>'key'))::numeric - (pri->>(x->>'key'))::numeric) / abs((pri->>(x->>'key'))::numeric), 1) end,
        'pct_of_base', case when base_amt is not null and coalesce(x->>'kind', 'flow') = 'flow'
                            then round(100 * (cur->>(x->>'key'))::numeric / base_amt, 1) end,
        'flag', abs((cur->>(x->>'key'))::numeric - (pri->>(x->>'key'))::numeric) >= 100
                and ((pri->>(x->>'key'))::numeric = 0
                     or abs((cur->>(x->>'key'))::numeric - (pri->>(x->>'key'))::numeric) >= 0.2 * abs((pri->>(x->>'key'))::numeric)),
        'why', accounting.fr_rule_text(x)) order by o)
      from jsonb_array_elements(t.lines) with ordinality as j(x, o)),
    'flag_rule', 'Flagged when the change is at least 100 and at least 20% of the period before (or the period before was nil).');
end $$;

revoke all on function accounting.fr_list_templates(uuid) from public, anon;
revoke all on function accounting.fr_run_template(uuid, text, date, date) from public, anon;
grant execute on function accounting.fr_list_templates(uuid) to authenticated;
grant execute on function accounting.fr_run_template(uuid, text, date, date) to authenticated;

-- Built-in templates. Re-running the migration refreshes them.
insert into accounting.fr_templates (key, kind, title, summary, country, sort, lines) values
('uk_small_pl', 'regulatory', 'Profit and loss, small company format', 'UK FRS 102 Section 1A layout for the accounts filed with Companies House and HMRC. Check the final figures with your accountant before filing.', 'GB', 10,
 '[{"key":"rev","label":"Turnover","types":["revenue"],"side":"credit","base":true},
   {"key":"cos","label":"Cost of sales","types":["expense"],"side":"debit","match":["cost of","cogs","purchases","materials"]},
   {"key":"gp","label":"Gross profit","sum":["rev","-cos"]},
   {"key":"adm","label":"Administrative expenses","types":["expense"],"side":"debit","nomatch":["cost of","cogs","purchases","materials","interest","tax"]},
   {"key":"op","label":"Operating profit","sum":["gp","-adm"]},
   {"key":"int","label":"Interest payable","types":["expense"],"side":"debit","match":["interest"]},
   {"key":"pbt","label":"Profit before tax","sum":["op","-int"]},
   {"key":"tax","label":"Tax on profit","types":["expense"],"side":"debit","match":["tax"],"nomatch":["vat","payroll","property"]},
   {"key":"pat","label":"Profit for the financial year","sum":["pbt","-tax"]}]'),
('uk_small_bs', 'regulatory', 'Balance sheet, small company format', 'UK FRS 102 Section 1A balance sheet. Uses balances at the end date. Profit not yet closed into reserves shows on its own line.', 'GB', 20,
 '[{"key":"fa","label":"Fixed assets","types":["asset"],"side":"debit","kind":"balance","match":["fixed","equipment","property","vehicle","furniture","machinery","intangible","building","computer"]},
   {"key":"ca","label":"Current assets","types":["asset"],"side":"debit","kind":"balance","nomatch":["fixed","equipment","property","vehicle","furniture","machinery","intangible","building","computer"]},
   {"key":"cr","label":"Creditors","types":["liability"],"side":"credit","kind":"balance"},
   {"key":"na","label":"Net assets","sum":["fa","ca","-cr"]},
   {"key":"eq","label":"Capital and reserves","types":["equity"],"side":"credit","kind":"balance"},
   {"key":"open","label":"Profit not yet closed into reserves","types":["revenue","expense"],"side":"credit","kind":"balance"},
   {"key":"tf","label":"Total capital and reserves","sum":["eq","open"]}]'),
('uae_ct', 'regulatory', 'Corporate tax working, UAE', 'A first pass at taxable income for the UAE corporate tax return: half of entertainment and all fines are added back. An estimate to discuss with your tax agent, not a filed return.', 'AE', 30,
 '[{"key":"rev","label":"Revenue","types":["revenue"],"side":"credit","base":true},
   {"key":"exp","label":"All expenses","types":["expense"],"side":"debit"},
   {"key":"acc","label":"Accounting profit","sum":["rev","-exp"]},
   {"key":"ent","label":"Add back: half of entertainment","types":["expense"],"side":"debit","match":["entertain"],"factor":0.5},
   {"key":"fin","label":"Add back: fines and penalties","types":["expense"],"side":"debit","match":["fine","penalt"]},
   {"key":"ti","label":"Estimated taxable income","sum":["acc","ent","fin"]}]'),
('ifrs_pl_nature', 'regulatory', 'Income statement by nature (IFRS)', 'IAS 1 layout that groups costs by what they are: staff, depreciation and other. Suits most annual reports outside the UK small company rules.', null, 40,
 '[{"key":"rev","label":"Revenue","types":["revenue"],"side":"credit","base":true},
   {"key":"mat","label":"Raw materials and goods used","types":["expense"],"side":"debit","match":["cost of","cogs","purchases","materials"]},
   {"key":"emp","label":"Employee benefits expense","types":["expense"],"side":"debit","match":["salar","wage","payroll","pension","staff","bonus"]},
   {"key":"dep","label":"Depreciation and amortisation","types":["expense"],"side":"debit","match":["depreciat","amortis","amortiz"]},
   {"key":"fc","label":"Finance costs","types":["expense"],"side":"debit","match":["interest","bank charge"]},
   {"key":"oth","label":"Other expenses","types":["expense"],"side":"debit","nomatch":["cost of","cogs","purchases","materials","salar","wage","payroll","pension","staff","bonus","depreciat","amortis","amortiz","interest","bank charge","income tax","corporate tax"]},
   {"key":"pbt","label":"Profit before tax","sum":["rev","-mat","-emp","-dep","-fc","-oth"]},
   {"key":"tax","label":"Income tax expense","types":["expense"],"side":"debit","match":["income tax","corporate tax"]},
   {"key":"pat","label":"Profit for the year","sum":["pbt","-tax"]}]'),
('mgmt_contribution', 'management', 'Contribution report', 'Sales less the costs that rise and fall with sales gives contribution: what is left to pay fixed costs. Shows how much each extra sale is worth.', null, 110,
 '[{"key":"rev","label":"Sales","types":["revenue"],"side":"credit","base":true},
   {"key":"var","label":"Variable costs","types":["expense"],"side":"debit","match":["cost of","cogs","purchases","materials","freight","shipping","delivery","commission","packaging"]},
   {"key":"con","label":"Contribution","sum":["rev","-var"]},
   {"key":"fix","label":"Fixed costs","types":["expense"],"side":"debit","nomatch":["cost of","cogs","purchases","materials","freight","shipping","delivery","commission","packaging"]},
   {"key":"op","label":"Operating profit","sum":["con","-fix"]}]'),
('mgmt_overheads', 'management', 'Overheads by type', 'Where the running costs go: staff, premises, marketing, professional fees and the rest, each as a share of sales.', null, 120,
 '[{"key":"rev","label":"Sales (for comparison)","types":["revenue"],"side":"credit","base":true},
   {"key":"staff","label":"Staff costs","types":["expense"],"side":"debit","match":["salar","wage","payroll","pension","staff","bonus"]},
   {"key":"prem","label":"Premises","types":["expense"],"side":"debit","match":["rent","rates","utilit","electric","water","repairs","cleaning"]},
   {"key":"mkt","label":"Marketing","types":["expense"],"side":"debit","match":["market","advert","promotion"]},
   {"key":"prof","label":"Professional fees","types":["expense"],"side":"debit","match":["legal","accountan","consult","audit","professional"]},
   {"key":"oth","label":"Other overheads","types":["expense"],"side":"debit","nomatch":["cost of","cogs","purchases","materials","salar","wage","payroll","pension","staff","bonus","rent","rates","utilit","electric","water","repairs","cleaning","market","advert","promotion","legal","accountan","consult","audit","professional"]},
   {"key":"tot","label":"Total overheads","sum":["staff","prem","mkt","prof","oth"]}]'),
('mgmt_kpi', 'management', 'Monthly management pack', 'The handful of numbers an owner checks each month: sales, gross profit, profit, cash, what customers owe and what you owe suppliers.', null, 130,
 '[{"key":"rev","label":"Sales","types":["revenue"],"side":"credit","base":true},
   {"key":"cos","label":"Cost of sales","types":["expense"],"side":"debit","match":["cost of","cogs","purchases","materials"]},
   {"key":"gp","label":"Gross profit","sum":["rev","-cos"]},
   {"key":"np","label":"Net profit","types":["revenue","expense"],"side":"credit"},
   {"key":"cash","label":"Cash and bank at the end date","types":["asset"],"side":"debit","kind":"balance","match":["cash","bank"]},
   {"key":"ar","label":"Customers owe you","types":["asset"],"side":"debit","kind":"balance","match":["receivable","debtor"]},
   {"key":"ap","label":"You owe suppliers","types":["liability"],"side":"credit","kind":"balance","match":["payable","creditor"]}]')
on conflict (key) do update set kind = excluded.kind, title = excluded.title, summary = excluded.summary,
  country = excluded.country, sort = excluded.sort, lines = excluded.lines;

revoke all on function accounting.fr_rule_text(jsonb) from public, anon;
grant execute on function accounting.fr_rule_text(jsonb) to authenticated;
