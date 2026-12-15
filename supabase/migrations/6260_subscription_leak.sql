-- 6260 Subscription leak (own spend).
--
-- The software and service subscriptions the company itself pays for, found in three places that already exist:
--   supplier bills   accounting.bills (not void or draft), one supplier over and over
--   expenses         accounting.expenses, same description over and over once month and number are stripped out
--   card spend       spend.card_transactions (company card charges; personal and ignored ones left out; refunds are negative so left out)
-- Rules only, no AI, read only: no new tables. Owners, admins and accountants (analytics.ceo_role), like the CEO view.
--
-- What it says:
--   * a subscription is a monthly, quarterly or yearly charge to the same supplier (or the same product, see below) that
--     looks like software or a service: the product is in the known list below, OR the expense category / ledger account
--     reads like software, subscription, licence, hosting, SaaS, OR it is a repeating company card charge.
--     Bills and expenses for rent, payroll and the like are not subscriptions unless they match one of those.
--   * price rise: the latest charge is 5% or more above the one before (small swings from exchange rates are ignored).
--   * duplicates: two or more different known products of the same kind still being paid (two video meeting tools, two
--     project tools...). The saving shown is everything except the dearest one, so it is a "worth a look", not an order.
--   * stopped: it used to repeat and has not been charged for 1.5 gaps plus a week. Shown as "no longer billed", so the
--     owner can confirm the cancel worked or notice a charge that moved somewhere else.
--   * looks personal: streaming and entertainment names on a company bill, expense or card.
--   * yearly cost = latest charge x charges a year.
-- A known product (Zoom, Slack, AWS...) is one subscription even when it shows up as a bill, an expense line and a card
-- charge under different names: the three are merged on the product, and the same product on the same day for the same
-- amount is counted once.
--
-- Not a copy of the recurring spend audit (5640, build/spend-audit): that finds every repeating cost (rent, services,
-- weekly...) and lets the owner flag cancel or keep. This one only looks at software and subscriptions, adds company
-- card charges and the duplicate check, and has no flags of its own. Cancel/keep stays in 5640. It does not touch
-- bank fees or card fees (fee finder, 5810).
--
-- Detection needs: at least 3 charge dates (2 for a yearly one), a median gap in the monthly (26-35 days), quarterly
-- (80-100) or yearly (350-380) band, at least 60% of the gaps within 25% of the median, and at least 70% of the amounts
-- within half to double the median amount.

-- Normalise a supplier name, expense description or card merchant: lower case, months and numbers and punctuation gone,
-- company suffixes and filler words gone.
create or replace function analytics.sl_norm(p_text text)
returns text language sql immutable set search_path to '' as $$
  select left(btrim(regexp_replace(regexp_replace(regexp_replace(regexp_replace(lower(coalesce(p_text, '')),
    '\y(january|february|march|april|may|june|july|august|september|october|november|december|jan|feb|mar|apr|jun|jul|aug|sept|sep|oct|nov|dec|q[1-4])\y|[0-9]+', ' ', 'g'),
    '[^[:alpha:][:space:]]+', ' ', 'g'),
    '\y(inc|ltd|llc|limited|pty|corp|corporation|fze|fzco|gmbh|payment|payments|subscription|subscriptions|monthly|annual|yearly|invoice|bill|www|com|net|org|charge|renewal|recurring|the|and|pos|purchase)\y', ' ', 'g'),
    '\s+', ' ', 'g')), 60)
$$;

-- Known products: (order, pattern on the lower-cased text, name shown, kind). The first listed that matches wins.
create or replace function analytics.sl_products()
returns table (o bigint, p text, b text, k text) language sql immutable set search_path to '' as $$
  select row_number() over (), w.* from (values
      ('\y(zoom)\y', 'Zoom', 'Video meetings'), ('\ygoogle meet\y', 'Google Meet', 'Video meetings'),
      ('\y(microsoft teams|ms teams)\y', 'Microsoft Teams', 'Video meetings'), ('\ywebex\y', 'Webex', 'Video meetings'),
      ('\ygotomeeting\y', 'GoToMeeting', 'Video meetings'), ('\ywhereby\y', 'Whereby', 'Video meetings'),
      ('\yslack\y', 'Slack', 'Team chat'), ('\ydiscord\y', 'Discord', 'Team chat'),
      ('\yasana\y', 'Asana', 'Project tools'), ('\ytrello\y', 'Trello', 'Project tools'), ('\ymonday\.com\y|\ymonday com\y', 'Monday.com', 'Project tools'),
      ('\yclickup\y', 'ClickUp', 'Project tools'), ('\ynotion\y', 'Notion', 'Project tools'), ('\yjira\y', 'Jira', 'Project tools'),
      ('\ybasecamp\y', 'Basecamp', 'Project tools'), ('\yairtable\y', 'Airtable', 'Project tools'), ('\ywrike\y', 'Wrike', 'Project tools'),
      ('\y(aws|amazon web services)\y', 'AWS', 'Cloud hosting'), ('\yazure\y', 'Microsoft Azure', 'Cloud hosting'),
      ('\ygoogle cloud\y', 'Google Cloud', 'Cloud hosting'), ('\ydigital ?ocean\y', 'DigitalOcean', 'Cloud hosting'),
      ('\ylinode\y', 'Linode', 'Cloud hosting'), ('\yvultr\y', 'Vultr', 'Cloud hosting'), ('\yheroku\y', 'Heroku', 'Cloud hosting'),
      ('\yvercel\y', 'Vercel', 'Cloud hosting'), ('\ynetlify\y', 'Netlify', 'Cloud hosting'), ('\yrailway\.app\y|\yrailway corp\y', 'Railway', 'Cloud hosting'),
      ('\yhetzner\y', 'Hetzner', 'Cloud hosting'), ('\ycloudflare\y', 'Cloudflare', 'Cloud hosting'),
      ('\ydropbox\y', 'Dropbox', 'Cloud storage'), ('\ygoogle (drive|one|storage)\y', 'Google Drive', 'Cloud storage'),
      ('\yonedrive\y', 'OneDrive', 'Cloud storage'), ('\yicloud\y', 'iCloud', 'Cloud storage'), 
      ('\y(google workspace|gsuite|g suite)\y', 'Google Workspace', 'Office suite and email'),
      ('\y(microsoft|office) ?365\y|\ym365\y|\ymicrosoft office\y', 'Microsoft 365', 'Office suite and email'),
      ('\yzoho mail\y', 'Zoho Mail', 'Office suite and email'), ('\yproton\y', 'Proton', 'Office suite and email'),
      ('\yquickbooks\y', 'QuickBooks', 'Accounting software'), ('\yxero\y', 'Xero', 'Accounting software'),
      ('\yfreshbooks\y', 'FreshBooks', 'Accounting software'), ('\yzoho books\y', 'Zoho Books', 'Accounting software'),
      ('\yhubspot\y', 'HubSpot', 'CRM'), ('\ysalesforce\y', 'Salesforce', 'CRM'), ('\ypipedrive\y', 'Pipedrive', 'CRM'),
      ('\yzoho crm\y', 'Zoho CRM', 'CRM'), ('\yfreshsales\y', 'Freshsales', 'CRM'),
      ('\ymailchimp\y', 'Mailchimp', 'Email marketing'), ('\ysendgrid\y', 'SendGrid', 'Email marketing'),
      ('\yklaviyo\y', 'Klaviyo', 'Email marketing'), ('\yconstant contact\y', 'Constant Contact', 'Email marketing'),
      ('\y(brevo|sendinblue)\y', 'Brevo', 'Email marketing'), ('\ymailerlite\y', 'MailerLite', 'Email marketing'),
      ('\ycanva\y', 'Canva', 'Design tools'), ('\yfigma\y', 'Figma', 'Design tools'), ('\yadobe\y', 'Adobe', 'Design tools'),
      ('\ysketch\y', 'Sketch', 'Design tools'), ('\yinvision\y', 'InVision', 'Design tools'),
      ('\y(1|one) ?password\y', '1Password', 'Password managers'), ('\ylastpass\y', 'LastPass', 'Password managers'),
      ('\ydashlane\y', 'Dashlane', 'Password managers'), ('\ybitwarden\y', 'Bitwarden', 'Password managers'),
      ('\ynorton\y', 'Norton', 'Antivirus and security'), ('\ymcafee\y', 'McAfee', 'Antivirus and security'),
      ('\ykaspersky\y', 'Kaspersky', 'Antivirus and security'), ('\ybitdefender\y', 'Bitdefender', 'Antivirus and security'),
      ('\ycrowdstrike\y', 'CrowdStrike', 'Antivirus and security'), ('\ysophos\y', 'Sophos', 'Antivirus and security'),
      ('\ygodaddy\y', 'GoDaddy', 'Website and domains'), ('\ynamecheap\y', 'Namecheap', 'Website and domains'),
      ('\ywix\y', 'Wix', 'Website and domains'), ('\ysquarespace\y', 'Squarespace', 'Website and domains'),
      ('\yshopify\y', 'Shopify', 'Website and domains'), ('\ywp ?engine\y', 'WP Engine', 'Website and domains'),
      ('\y(chatgpt|openai)\y', 'OpenAI', 'AI assistants'), ('\y(anthropic|claude)\y', 'Anthropic', 'AI assistants'),
      ('\ycopilot\y', 'Copilot', 'AI assistants'), ('\ymidjourney\y', 'Midjourney', 'AI assistants'),
      ('\ydocusign\y', 'DocuSign', 'E-signature'), ('\ypandadoc\y', 'PandaDoc', 'E-signature'), ('\yhellosign\y', 'HelloSign', 'E-signature'),
      ('\ycalendly\y', 'Calendly', 'Scheduling'), ('\yacuity\y', 'Acuity', 'Scheduling'),
      ('\yzendesk\y', 'Zendesk', 'Customer support desk'), ('\yintercom\y', 'Intercom', 'Customer support desk'),
      ('\yfreshdesk\y', 'Freshdesk', 'Customer support desk'), ('\yhelp ?scout\y', 'Help Scout', 'Customer support desk'),
      ('\ynetflix\y', 'Netflix', 'Entertainment'), ('\yspotify\y', 'Spotify', 'Entertainment'), ('\ydisney\y', 'Disney+', 'Entertainment'),
      ('\yhulu\y', 'Hulu', 'Entertainment'), ('\yyoutube premium\y', 'YouTube Premium', 'Entertainment'),
      ('\yprime video\y', 'Prime Video', 'Entertainment'), ('\yapple music\y', 'Apple Music', 'Entertainment'),
      ('\yshahid\y', 'Shahid', 'Entertainment'), ('\yosn\y', 'OSN', 'Entertainment'), ('\yanghami\y', 'Anghami', 'Entertainment')
  ) as w(p, b, k)
$$;

create or replace function analytics.sl_brand(p_text text)
returns table (brand text, kind text) language sql immutable set search_path to '' as $$
  select v.b, v.k from analytics.sl_products() v where p_text ~ v.p order by v.o limit 1
$$;

-- The detector. No access check of its own: only subscription_leak (checks) and the monthly job call it.
-- One element per subscription found, newest-active first, dearest first.
create or replace function analytics.sl_scan(p_tenant uuid, p_months int default 24)
returns jsonb language sql stable security definer set search_path to '' as $$
  with raw as (
    select b.bill_date as d, v.name as lab, 'bill'::text as src,
           coalesce(nullif(b.base_amount, 0), b.amount * b.exchange_rate) as amt, ''::text as cat
      from accounting.bills b join accounting.vendors v on v.id = b.vendor_id and v.tenant_id = b.tenant_id
     where b.tenant_id = p_tenant and b.status not in ('void', 'draft')
       and b.bill_date >= current_date - make_interval(months => p_months)
    union all
    select e.expense_date, coalesce(nullif(btrim(e.description), ''), nullif(btrim(e.category), '')), 'expense', e.amount,
           coalesce(e.category, '') || ' ' || coalesce(a.name, '')
      from accounting.expenses e left join accounting.accounts a on a.id = e.account_id and a.tenant_id = e.tenant_id
     where e.tenant_id = p_tenant and e.expense_date is not null and e.expense_date >= current_date - make_interval(months => p_months)
    union all
    select t.txn_date, t.merchant, 'card', t.amount, coalesce(c.name, '')
      from spend.card_transactions t left join hr.expense_categories c on c.id = t.category_id and c.tenant_id = t.tenant_id
     where t.tenant_id = p_tenant and t.status not in ('personal', 'ignored') and t.amount > 0
       and t.txn_date >= current_date - make_interval(months => p_months)
  ),
  nm as (select raw.*, analytics.sl_norm(raw.lab) as norm from raw where raw.amt > 0),
  -- The product list is matched once per distinct name, and only names that hit one combined pattern are looked up
  -- (a long list of patterns tried against every row is slow).
  labels as (select distinct lower(nm.lab) as l from nm),
  big as (select string_agg(p, '|') as re from analytics.sl_products()),
  hit as (select x.l, br.brand, br.kind from labels x cross join big, lateral analytics.sl_brand(x.l) br where x.l ~ big.re),
  nb as (
    select nm.*, hit.brand, hit.kind from nm left join hit on hit.l = lower(nm.lab)
     where length(nm.norm) >= 3
  ),
  keyed as (
    select coalesce(lower(nb.brand), nb.norm) as k, nb.brand, nb.kind, nb.src, nb.d, nb.amt, nb.lab,
           nb.cat ~* '(software|subscription|licen[sc]e|hosting|saas|cloud|app\y|apps\y|online service|web service|domain)' as cat_hit
      from nb
  ),
  -- the same product, day and amount seen in two places is one charge
  dedup as (
    select k, d, amt, max(brand) as brand, max(kind) as kind, bool_or(cat_hit) as cat_hit,
           (array_agg(lab order by length(lab) desc))[1] as lab
      from keyed group by k, d, amt
  ),
  days as (
    select k, d, sum(amt) as amt, max(brand) as brand, max(kind) as kind, bool_or(cat_hit) as cat_hit,
           max(lab) as lab
      from dedup group by k, d
  ),
  seq as (select days.*, d - lag(d) over (partition by k order by d) as gap from days),
  g as (
    select k, max(brand) as brand, max(kind) as kind, bool_or(cat_hit) as cat_hit, max(lab) as lab, count(*) as n,
           min(d) as first_d, max(d) as last_d,
           percentile_cont(0.5) within group (order by gap) as med_gap,
           percentile_cont(0.5) within group (order by amt) as med_amt,
           (array_agg(amt order by d))[1] as first_amt,
           (array_agg(amt order by d desc))[1] as last_amt,
           (array_agg(amt order by d desc))[2] as prev_amt,
           (select array_agg(distinct kk.src) from keyed kk where kk.k = seq.k) as srcs
      from seq group by k having count(*) >= 2
  ),
  c as (
    select g.*,
      case when med_gap between 26 and 35 then 'monthly' when med_gap between 80 and 100 then 'quarterly'
           when med_gap between 350 and 380 then 'yearly' end as cadence,
      (select count(*) from seq s where s.k = g.k and s.gap between 0.75 * g.med_gap and 1.25 * g.med_gap)::numeric / (g.n - 1) as gap_share,
      (select count(*) from seq s where s.k = g.k and s.amt between 0.5 * g.med_amt and 2 * g.med_amt)::numeric / g.n as amt_share
      from g where med_gap is not null
  ),
  r as (
    select c.*, case cadence when 'monthly' then 12 when 'quarterly' then 4 else 1 end as per_year, round(med_gap)::int as gap_days
      from c
     where cadence is not null and gap_share >= 0.6 and amt_share >= 0.7
       and n >= case cadence when 'yearly' then 2 else 3 end
       and (kind is not null or cat_hit or 'card' = any(srcs))
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'key', r.k, 'label', coalesce(r.brand, initcap(r.lab)), 'kind', r.kind, 'sources', to_jsonb(r.srcs), 'cadence', r.cadence,
    'count', r.n, 'first_seen', r.first_d, 'last_seen', r.last_d, 'next_expected', r.last_d + r.gap_days,
    'first_amount', round(r.first_amt, 2), 'last_amount', round(r.last_amt, 2), 'prev_amount', round(r.prev_amt, 2),
    'per_year', round(r.last_amt * r.per_year, 2),
    'last_step_pct', case when r.prev_amt > 0 then round((r.last_amt / r.prev_amt - 1) * 100, 1) end,
    'since_first_pct', case when r.first_amt > 0 then round((r.last_amt / r.first_amt - 1) * 100, 1) end,
    'rise_per_year', case when r.prev_amt > 0 and r.last_amt > r.prev_amt then round((r.last_amt - r.prev_amt) * r.per_year, 2) else 0 end,
    'active', r.last_d >= current_date - (1.5 * r.gap_days + 7)::int,
    'price_rise', r.last_d >= current_date - (1.5 * r.gap_days + 7)::int and r.prev_amt > 0 and r.last_amt >= r.prev_amt * 1.05,
    'looks_personal', r.kind = 'Entertainment'
  ) order by (r.last_d >= current_date - (1.5 * r.gap_days + 7)::int) desc, r.last_amt * r.per_year desc), '[]'::jsonb)
  from r
$$;

-- The whole answer for one company: the items, the duplicate groups and the totals. No role check.
create or replace function analytics.sl_build(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_items jsonb := analytics.sl_scan(p_tenant, 24); v_dups jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object(
      'kind', d.kind, 'count', d.n, 'total_per_year', d.total, 'save_per_year', d.total - d.top, 'items', d.items) order by d.total - d.top desc), '[]'::jsonb)
    into v_dups
    from (select i->>'kind' as kind, count(*) as n, sum((i->>'per_year')::numeric) as total, max((i->>'per_year')::numeric) as top,
                 jsonb_agg(jsonb_build_object('label', i->>'label', 'per_year', (i->>'per_year')::numeric) order by (i->>'per_year')::numeric desc) as items
            from jsonb_array_elements(v_items) i
           where (i->>'active')::boolean and i->>'kind' is not null and i->>'kind' <> 'Entertainment'
           group by i->>'kind' having count(*) >= 2) d;
  return jsonb_build_object(
    'base', coalesce(accounting.base_currency(p_tenant), 'USD'), 'items', v_items, 'duplicates', v_dups,
    'summary', (select jsonb_build_object(
      'subscriptions', count(*) filter (where (i->>'active')::boolean),
      'per_year', coalesce(sum((i->>'per_year')::numeric) filter (where (i->>'active')::boolean), 0),
      'price_rises', count(*) filter (where (i->>'price_rise')::boolean),
      'rise_per_year', coalesce(sum((i->>'rise_per_year')::numeric) filter (where (i->>'price_rise')::boolean), 0),
      'duplicate_groups', jsonb_array_length(v_dups),
      'duplicate_save_per_year', coalesce((select sum((x->>'save_per_year')::numeric) from jsonb_array_elements(v_dups) x), 0),
      'stopped', count(*) filter (where not (i->>'active')::boolean),
      'stopped_per_year', coalesce(sum((i->>'per_year')::numeric) filter (where not (i->>'active')::boolean), 0),
      'personal', count(*) filter (where (i->>'active')::boolean and (i->>'looks_personal')::boolean))
      from jsonb_array_elements(v_items) i));
end $$;

-- What the card calls
create or replace function analytics.subscription_leak(p_tenant uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
begin
  perform analytics.ceo_role(p_tenant);
  return analytics.sl_build(p_tenant);
end $$;

-- Monthly (1st, 09:42 UTC): one note per owner when there is a price rise, a duplicate or something that looks personal.
-- One note per company per month at most.
create or replace function analytics.subscription_leak_notify_all()
returns int language plpgsql volatile security definer set search_path to '' as $$
declare t record; r jsonb; s jsonb; n int := 0; v_key text := to_char(current_date, 'YYYY-MM'); v_body text; v_cur text;
begin
  for t in
    select distinct m.tenant_id from public.tenant_members m
     where m.role = 'owner'
       and (exists (select 1 from accounting.bills b where b.tenant_id = m.tenant_id)
            or exists (select 1 from accounting.expenses e where e.tenant_id = m.tenant_id)
            or exists (select 1 from spend.card_transactions c where c.tenant_id = m.tenant_id))
  loop
    begin
      r := analytics.sl_build(t.tenant_id);
      s := r->'summary';
      if (s->>'price_rises')::int > 0 or (s->>'duplicate_groups')::int > 0 or (s->>'personal')::int > 0 then
        v_cur := r->>'base';
        v_body := (s->>'subscriptions') || ' subscriptions cost about ' || (s->>'per_year') || ' ' || v_cur || ' a year.'
          || case when (s->>'price_rises')::int > 0 then ' ' || (s->>'price_rises') || ' went up in price (about ' || (s->>'rise_per_year') || ' ' || v_cur || ' a year more).' else '' end
          || case when (s->>'duplicate_groups')::int > 0 then ' ' || (s->>'duplicate_groups') || ' kind(s) have more than one tool, up to ' || (s->>'duplicate_save_per_year') || ' ' || v_cur || ' a year to look at.' else '' end
          || case when (s->>'personal')::int > 0 then ' ' || (s->>'personal') || ' look(s) personal.' else '' end;
        insert into crm.notifications (tenant_id, user_id, title, body, link, dedupe_key, category)
        select t.tenant_id, o.user_id, 'Subscriptions: something to look at', v_body,
               '/dashboard/spend#subscription-leak', 'subscription-leak:' || v_key, 'insights'
          from public.tenant_members o where o.tenant_id = t.tenant_id and o.role = 'owner'
        on conflict do nothing;
        n := n + 1;
      end if;
    exception when others then
      null; -- one company's broken data must not stop the others
    end;
  end loop;
  return n;
end $$;

revoke all on function analytics.sl_norm(text), analytics.sl_products(), analytics.sl_brand(text), analytics.sl_scan(uuid, int),
  analytics.sl_build(uuid), analytics.subscription_leak_notify_all() from public, anon, authenticated;
revoke all on function analytics.subscription_leak(uuid) from public, anon;
grant execute on function analytics.subscription_leak(uuid) to authenticated;

select cron.schedule('subscription-leak-monthly', '42 9 1 * *', 'select analytics.subscription_leak_notify_all()')
 where not exists (select 1 from cron.job where jobname = 'subscription-leak-monthly');
