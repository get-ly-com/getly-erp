// Scores every industry screen 1-5 on the seven areas of docs/design/MASTERPIECE.md.
// Run: node scripts/score-screens.mjs   -> scripts/screen-designs/SCORE.md
// Shared runtime (records.tsx, PatternViews.tsx) gives each area a ceiling; per-screen design data takes points off.
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { registerHooks } from 'node:module';
registerHooks({ resolve(spec, ctx, next) { try { return next(spec, ctx); } catch (e) { if (spec.startsWith('.') && !spec.endsWith('.ts')) return next(spec + '.ts', ctx); throw e; } } });
const here = dirname(fileURLToPath(import.meta.url));
const lib = join(here, '../lib');
const { fullDesign } = await import(pathToFileURL(join(lib, 'screenPatterns.ts')).href);
const data = JSON.parse(readFileSync(join(here, '../public/data/industry-screens.json'), 'utf8'));

// Runtime ceilings (checked by hand in records.tsx / PatternViews.tsx / screenPatterns.module.css)
const CEIL = { a11y: 5, interaction: 5, layout: 5, hierarchy: 5, charts: 5, filtering: 5, decision: 5 };
const CHART_VIEWS = new Set(['chart', 'ledger', 'gauge']); // svg/bar with aria-label + table, but no hover/keyboard readout
const AREAS = Object.keys(CEIL);
const NAMES = { a11y: 'Accessibility', interaction: 'Interaction & feedback', layout: 'Layout & responsive', hierarchy: 'Visual hierarchy', charts: 'Charts & data', filtering: 'Filtering & navigation', decision: 'Decision support' };
const ATTN = new Set(['late', 'sla_breached', 'failed', 'expiring_30', 'ending_30', 'expired', 'by_severity_high', 'unsigned', 'next_up', 'pass_rate', 'in_range_rate']);

const tally = Object.fromEntries(AREAS.map((a) => [a, [0, 0, 0, 0, 0, 0]]));
const reasons = {}; const byView = {}; const byPat = {}; const worst = [];
let n = 0, perfect = 0, sumAvg = 0; const minDist = [0, 0, 0, 0, 0, 0];
const why = (k) => (reasons[k] = (reasons[k] || 0) + 1);
for (const [trade, list] of Object.entries(data)) for (const s of list) {
  n++;
  const d = fullDesign(s); const P = d.pattern; const v = P.list.view;
  const f = Object.fromEntries(s.fields.map((x) => [x.key, x]));
  const sc = { ...CEIL }; const r = [];
  const hit = (a, k) => { sc[a]--; r.push(k); why(`${NAMES[a]}: ${k}`); };
  // Accessibility
  const labels = s.fields.map((x) => (x.label || '').trim().toLowerCase());
  if (new Set(labels).size !== labels.length) hit('a11y', 'two fields share a label');
  if (s.fields.some((x) => !x.label || /_/.test(x.label))) hit('a11y', 'field without a readable label');
  // Interaction
  if (!P.copy?.emptyTitle || !P.copy?.primaryVerb) hit('interaction', 'no pattern empty-state copy');
  // Layout
  if (d.columns.length > 5) hit('layout', 'more than 5 list columns at phone width');
  if (s.fields.length > 8 && d.sections.length < 2) hit('layout', 'long form in one section');
  if (d.sections.some((x) => x.fields.length > 10)) hit('layout', 'form section over 10 fields');
  // Visual hierarchy
  const tt = f[d.titleKey]?.type;
  if (['date', 'datetime', 'number', 'boolean'].includes(tt)) hit('hierarchy', `headline is a ${tt} field`);
  // Summary tiles that can never show a value
  const dead = P.summary.filter((t) => (['avg_metric', 'sum_metric', 'latest_metric'].includes(t.calc) && !d.metricKey)
    || (t.calc === 'in_range_rate' && !(d.minKey || d.maxKey)) || (['expiring_30', 'ending_30', 'expired'].includes(t.calc) && !(d.archetype === 'agreement' ? d.endKey : d.dateKey))
    || (t.calc === 'by_severity_high' && !d.severityKey));
  if (dead.length) hit('hierarchy', 'summary tile that always shows —');
  // Charts & data
  const fits = v === 'matrix' ? d.likelihoodKey && d.impactKey : v === 'gauge' ? d.metricKey && d.targetKey : v === 'chart' || v === 'ledger' ? d.metricKey : v === 'roster' ? d.checkKeys.length > 1 : v === 'agenda' || v === 'calendar' ? d.dateKey : true;
  if (!fits) { hit('charts', `${v} view falls back (missing data)`); sc.charts--; }
  else if (CHART_VIEWS.has(v)) hit('charts', 'chart has no hover/keyboard readout');
  // Filtering: search + status pills with counts + clear filters + ?type= deep link are shared
  if (!d.chipKeys.length && !d.resultKey && !d.severityKey && P.list.groupBy === 'none') hit('filtering', 'nothing to group or filter by beyond status');
  // Decision support
  const live = P.summary.filter((t) => ATTN.has(t.calc) && !dead.includes(t)).length;
  if (live === 0) { hit('decision', 'no live "needs attention" tile'); sc.decision--; } else if (live === 1) hit('decision', 'only one "needs attention" tile');
  for (const a of AREAS) { sc[a] = Math.max(1, sc[a]); tally[a][sc[a]]++; }
  const mn = Math.min(...AREAS.map((a) => sc[a])); const avg = AREAS.reduce((t, a) => t + sc[a], 0) / AREAS.length;
  minDist[mn]++; sumAvg += avg; if (mn === 5) perfect++;
  (byView[v] ||= { n: 0, s: 0, p: 0 }); byView[v].n++; byView[v].s += avg; if (mn === 5) byView[v].p++;
  (byPat[P.name] ||= { n: 0, s: 0, p: 0 }); byPat[P.name].n++; byPat[P.name].s += avg; if (mn === 5) byPat[P.name].p++;
  worst.push({ avg, mn, where: `${trade} / ${s.name}`, r });
}
const pc = (x) => `${((x / n) * 100).toFixed(1)}%`;
worst.sort((a, b) => a.avg - b.avg);
const out = [
  '# Industry screen score (MASTERPIECE 7-area rubric)', '', `Scored by \`scripts/score-screens.mjs\` on ${new Date().toISOString().slice(0, 10)}.`, '',
  `- Screens scored: **${n.toLocaleString()}**`,
  `- Average score: **${(sumAvg / n).toFixed(2)} / 5**`,
  `- At 5 in every area (ship bar): **${perfect.toLocaleString()} (${pc(perfect)})**`,
  `- Lowest area per screen: 5 → ${minDist[5].toLocaleString()}, 4 → ${minDist[4].toLocaleString()}, 3 → ${minDist[3].toLocaleString()}, 2 → ${minDist[2].toLocaleString()}, 1 → ${minDist[1].toLocaleString()}`, '',
  '## By area', '', '| Area | Avg | at 5 | at 4 | at 3 or less |', '|---|---:|---:|---:|---:|',
  ...AREAS.map((a) => { const t = tally[a]; const avg = t.reduce((s, c, i) => s + c * i, 0) / n; return `| ${NAMES[a]} | ${avg.toFixed(2)} | ${pc(t[5])} | ${pc(t[4])} | ${pc(t[1] + t[2] + t[3])} |`; }),
  '', '## What costs points', '', '| Reason | Screens |', '|---|---:|', ...Object.entries(reasons).sort((a, b) => b[1] - a[1]).map(([k, c]) => `| ${k} | ${c.toLocaleString()} |`),
  '', '## By view', '', '| View | Screens | Avg | Ship-ready |', '|---|---:|---:|---:|', ...Object.entries(byView).sort((a, b) => a[1].s / a[1].n - b[1].s / b[1].n).map(([k, x]) => `| ${k} | ${x.n.toLocaleString()} | ${(x.s / x.n).toFixed(2)} | ${((x.p / x.n) * 100).toFixed(0)}% |`),
  '', '## Weakest 10 patterns', '', '| Pattern | Screens | Avg | Ship-ready |', '|---|---:|---:|---:|', ...Object.entries(byPat).sort((a, b) => a[1].s / a[1].n - b[1].s / b[1].n).slice(0, 10).map(([k, x]) => `| ${k} | ${x.n.toLocaleString()} | ${(x.s / x.n).toFixed(2)} | ${((x.p / x.n) * 100).toFixed(0)}% |`),
  '', '## Lowest 20 screens', '', ...worst.slice(0, 20).map((w) => `- ${w.avg.toFixed(2)} ${w.where}: ${w.r.join('; ')}`), '',
].join('\n');
writeFileSync(join(here, 'screen-designs/SCORE.md'), out);
console.log(out);
