#!/usr/bin/env node
// Builds the seed for core.module_manifest from what really exists. Nothing here is made up:
//   - modules, names, home paths and domains come from frontend/lib/nav.ts (the sidebar). A module is
//     every product that is not an alias (aliases are shortcuts into another module's pages).
//     The 8 domains are the 8 labelled sidebar groups: Sales, Money, Operations, People, Education,
//     Insights, Governance, Workspace. Items outside those groups get the group they sit closest to
//     (see EXTRA_DOMAIN).
//   - routes are the page files under frontend/pages that sit under the module's home path.
//   - schemas follow access.module_of / access.finance_module (the permission engine), split by table
//     prefix where one schema serves two modules (see OWN). Tables are listed in the database at apply
//     time from these rules, so the seed never lists a table that is not there.
//   - events: core.events types that the database writes for the module's tables (from core.emit calls in
//     function bodies and from rows already in core.events), plus the outside webhook events fired by
//     integrations.on_* triggers on the module's tables.
//   - dependencies: frontend/lib/modules.ts `needs`, plus foreign keys from the module's tables into
//     another module's tables.
//   - jobs: pg_cron jobs whose command calls a function in one of the module's schemas.
// catalog.json is a read-only dump of the live catalog (query at the bottom of this file).
//
//   node scripts/platform/build-module-manifest.mjs > supabase/migrations/_manifest_seed.sql
import fs from 'node:fs';
import path from 'node:path';
import url from 'node:url';

const here = path.dirname(url.fileURLToPath(import.meta.url));
const root = path.resolve(here, '../..');
const catalog = JSON.parse(fs.readFileSync(path.join(here, 'catalog.json'), 'utf8'));
const navSrc = fs.readFileSync(path.join(root, 'frontend/lib/nav.ts'), 'utf8');
const modulesSrc = fs.readFileSync(path.join(root, 'frontend/lib/modules.ts'), 'utf8');

// ---- modules from the sidebar
const products = {};
for (const m of navSrc.matchAll(/(\w+): \{ key: '(\w+)', name: '([^']+)', path: '([^']+)'([^\n]*)/g)) {
  products[m[2]] = { id: m[2], name: m[3], path: m[4], alias: /alias: true/.test(m[5]) };
}
const today = navSrc.match(/TODAY: NavProduct = \{ key: '(\w+)', name: '([^']+)', path: '([^']+)'/);
products[today[1]] = { id: today[1], name: today[2], path: today[3], alias: false };

const DOMAINS = { Sales: 'sales', Money: 'money', Operations: 'operations', People: 'people', Education: 'education', Insights: 'insights', Governance: 'governance', Workspace: 'workspace' };
const domainOf = {};
for (const g of navSrc.matchAll(/\{ label: '([^']*)', items: \[([^\]]*)\] \}/g)) {
  for (const item of g[2].matchAll(/P\.(\w+)|TODAY/g)) {
    const key = item[1] || 'today';
    if (DOMAINS[g[1]]) domainOf[key] = DOMAINS[g[1]];
  }
}
// Not in a labelled group: the top group (Today, Assistant, Brain), the admin group and the footer
const EXTRA_DOMAIN = { today: 'insights', assistant: 'insights', brain: 'insights', access: 'governance', security: 'governance', morning: 'insights', team: 'workspace' };

// ---- which schema tables each module owns: [schema, include regex, exclude regex]
const OWN = {
  accounting: [['accounting'], ['einvoice']],
  finance: [['treasury'], ['planning', null, '^(agent_|morning_)']],
  revenue: [['revenue', null, '^(trips|trip_|travel_)']],
  travel: [['revenue', '^(trips|trip_|travel_)']],
  subscriptions: [['billing']],
  spend: [['spend'], ['procure']],
  inventory: [['inventory']],
  crm: [['crm']],
  discovery: [['discovery']],
  marketing: [['marketing']],
  social: [['social']],
  chat: [['chat']],
  shop: [['commerce'], ['pos']],
  partners: [['market']],
  projects: [['projects']],
  field: [['field']],
  manufacturing: [['mfg']],
  iot: [['iot']],
  hr: [['hr'], ['learning', null, '^school_'], ['payroll']],
  school: [['learning', '^school_']],
  compensation: [['comp']],
  workforce: [['workforce']],
  scheduler: [['scheduler', null, '^meeting']],
  meetings: [['scheduler', '^meeting']],
  governance: [['grc'], ['compliance']],
  docs: [['docs']],
  discuss: [['discuss']],
  analytics: [['analytics'], ['intelligence'], ['explain'], ['reports']],
  brain: [['brain'], ['planning', '^agent_']],
  morning: [['planning', '^morning_']],
  integrations: [['integrations', null, '^api_'], ['core', '^(events|workflows|workflow_runs|event_)']],
  developer_api: [['integrations', '^api_']],
  access: [['access']],
  countries: [['core', '^(country_packs|tenant_countries)$']],
  industries: [['core', '^(industry_|tenant_industry|tenant_classification|nace_isic4|taxonomy_dimensions|kpi_)']],
  templates: [['core', '^(module_templates|tenant_templates)$']],
  assistant: [['core', '^assistant_']],
  team: [['public', '^(tenants|tenant_members|tenant_invites)$']],
  import: [['public', '^switch_import']]
};

const rx = (s) => (s ? new RegExp(s) : null);
const tablesFor = (id) => (OWN[id] || []).flatMap(([schema, inc, exc]) =>
  (catalog.tables[schema] || []).filter((t) => (!inc || rx(inc).test(t)) && (!exc || !rx(exc).test(t))).map((t) => `${schema}.${t}`));

// ---- routes from page files
const pagesDir = path.join(root, 'frontend/pages');
const routes = [];
const walk = (dir) => {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) walk(p);
    else if (/\.tsx$/.test(e.name)) {
      let r = '/' + path.relative(pagesDir, p).replace(/\\/g, '/').replace(/\.tsx$/, '');
      r = r.replace(/\/index$/, '') || '/';
      routes.push(r);
    }
  }
};
walk(path.join(pagesDir, 'dashboard'));
routes.sort();

// ---- dependencies declared in lib/modules.ts
const needs = {};
for (const m of modulesSrc.matchAll(/\{ key: '(\w+)'[^\n]*?needs: \[([^\]]*)\]/g)) {
  needs[m[1]] = [...m[2].matchAll(/'(\w+)'/g)].map((x) => x[1]);
}

const ids = Object.values(products).filter((p) => !p.alias).map((p) => p.id);
const owner = {};
for (const id of ids) for (const t of tablesFor(id)) owner[t] = id;
const qualify = (t) => (t.includes('.') ? t : `public.${t}`);

// ---- events: core.emit calls in function bodies + types already seen + webhook triggers
const evType = (expr) => {
  const lit = expr.match(/^'([a-z_.]+)'$/);
  if (lit) return [lit[1]];
  const pre = expr.match(/^'([a-z_]+\.)' \|\|/);
  if (pre) return [`${pre[1]}<status>`];
  return [...expr.matchAll(/'([a-z_]+\.[a-z_]+)'/g)].map((x) => x[1]);
};
const events = {};
const webhookEvents = {};
const add = (bag, table, ev) => {
  const id = owner[qualify(table)];
  if (!id) return;
  (bag[id] ||= new Set()).add(ev);
};
for (const [table, expr] of catalog.emit_calls) for (const ev of evType(expr)) add(events, table, ev);
for (const [table, ev] of catalog.events_seen) add(events, table, ev);
for (const [table, ev] of catalog.webhook_events) add(webhookEvents, table, ev);

// ---- dependencies from foreign keys between modules
const deps = {};
for (const id of ids) deps[id] = new Set(needs[id] || []);
for (const [from, to] of catalog.fks) {
  const a = owner[qualify(from)];
  const b = owner[qualify(to)];
  // Every module points at the company (public.tenants), so that link says nothing and is left out
  if (a && b && a !== b && b !== 'team') deps[a].add(b);
}

// ---- jobs per module: a job counts for a module when it calls a function in a schema the module owns.
// Where a schema is split between modules, the function name decides (by default the same prefix rule as
// the tables; JOB_FN overrides it where the function names don't follow the table prefixes).
const JOB_FN = {
  finance: { planning: [null, '^(morning_|run_agents|measure_outcomes)'] },
  brain: { planning: ['^(run_agents|measure_outcomes)', null] }
};
const schemasOf = (id) => [...new Set((OWN[id] || []).map(([schema]) => schema))];
const jobs = {};
for (const [name, command] of catalog.jobs) {
  const called = [...command.matchAll(/\b([a-z_]+)\.([a-z_]+)\s*\(/gi)].map((x) => [x[1].toLowerCase(), x[2].toLowerCase()]);
  for (const id of ids) {
    const hit = (OWN[id] || []).some(([schema, inc, exc]) => {
      // core and public are shared, so they never pull a job into a module
      if (schema === 'core' || schema === 'public') return false;
      const [fi, fe] = JOB_FN[id]?.[schema] || [inc, exc];
      return called.some(([s, fn]) => s === schema && (!fi || rx(fi).test(fn)) && (!fe || !rx(fe).test(fn)));
    });
    if (hit) (jobs[id] ||= []).push(name);
  }
}

const q = (s) => `'${String(s).replace(/'/g, "''")}'`;
const arr = (xs) => (xs.length ? `array[${xs.map(q).join(',')}]` : `'{}'::text[]`);
const ruleJson = (id) => q(JSON.stringify((OWN[id] || []).map(([schema, include, exclude]) => ({ schema, include: include || null, exclude: exclude || null }))));

const rows = ids.map((id) => {
  const p = products[id];
  const domain = domainOf[id] || EXTRA_DOMAIN[id];
  if (!domain) throw new Error(`No domain for ${id}`);
  const base = p.path;
  const own = routes.filter((r) => r === base || r.startsWith(base + '/'));
  return `  (${[q(id), q(p.name), q(domain), q(base), arr(schemasOf(id)), ruleJson(id) + '::jsonb', arr(own),
    arr([...(events[id] || [])].sort()), arr([...(webhookEvents[id] || [])].sort()), arr([...deps[id]].sort()), arr((jobs[id] || []).sort())].join(', ')})`;
});

const unmapped = Object.keys(catalog.tables).filter((s) => !Object.values(OWN).some((rules) => rules.some(([x]) => x === s)));
process.stdout.write(`-- Generated by scripts/platform/build-module-manifest.mjs from frontend/lib/nav.ts, frontend/pages,
-- frontend/lib/modules.ts and scripts/platform/catalog.json (live catalog read ${catalog.generated_at}). Do not edit by hand.
-- ${ids.length} modules. Schemas in the catalog not owned by any module: ${unmapped.join(', ') || 'none'}.
insert into core.module_manifest (id, name, domain, home_path, schemas, table_rules, routes, events, webhook_events, depends_on, jobs)
values
${rows.join(',\n')}
on conflict (id) do nothing;
`);

/* catalog.json query (read-only):
with sch as (select unnest(array['accounting','einvoice','treasury','planning','revenue','billing','spend','procure','inventory','crm',
  'discovery','marketing','social','chat','commerce','pos','market','projects','field','mfg','iot','hr','learning','payroll','comp',
  'workforce','scheduler','grc','compliance','docs','discuss','analytics','intelligence','explain','reports','brain','integrations',
  'access','core','public']) s)
select json_build_object(
 'generated_at', now(),
 'tables', (select json_object_agg(s, t) from (select c.relnamespace::regnamespace::text s, json_agg(c.relname order by c.relname) t
   from pg_class c where c.relkind in ('r','p') and not c.relispartition and c.relnamespace::regnamespace::text in (select s from sch) group by 1) x),
 'fks', (select json_agg(distinct jsonb_build_array(c.conrelid::regclass::text, c.confrelid::regclass::text)) from pg_constraint c
   join pg_class a on a.oid=c.conrelid join pg_class b on b.oid=c.confrelid where c.contype='f' and a.relnamespace<>b.relnamespace
   and a.relnamespace::regnamespace::text in (select s from sch) and b.relnamespace::regnamespace::text in (select s from sch)),
 'jobs', (select json_agg(json_build_array(jobname, command) order by jobname) from cron.job),
 'events_seen', (select json_agg(distinct jsonb_build_array(entity_table, event_type)) from core.events),
 'emit_calls', (select json_agg(distinct jsonb_build_array(m[2], m[1])) from pg_proc p, regexp_matches(p.prosrc,
   'core\.emit\(\s*[^,]+,\s*(''[a-z_.]+''|[^,]+?),\s*''([a-z_]+\.[a-z_]+)''', 'g') m where p.prosrc ilike '%core.emit(%'),
 'webhook_events', (select json_agg(distinct jsonb_build_array(t.tgrelid::regclass::text, e)) from pg_trigger t join pg_proc p on p.oid=t.tgfoid
   join pg_namespace n on n.oid=p.pronamespace, unnest(integrations.event_names()) e
   where n.nspname='integrations' and p.proname like 'on\_%' and p.prosrc like '%''' || e || '''%')) j;
*/
