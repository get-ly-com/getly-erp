import Link from 'next/link';
import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AnalyticsNav from '@/components/AnalyticsNav';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import ErrorNotice from '@/components/ErrorNotice';
import { Card } from '@/components/PlanningKit';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import useSubmit from '@/lib/useSubmit';
import f from '@/styles/frameworks.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Consulting toolkit (migrations 977, 977k): 49 consulting frameworks in six families, each started from the company's own books by fixed rules
// (analytics.framework -> suggestions), kept and extended by people (intelligence.framework_items). No AI, no outside data.

type Summary = { key: string; family: 'strategy' | 'problem' | 'operations' | 'finance' | 'customers' | 'people'; name: string; purpose: string; items: number; team?: boolean };
type Section = { key: string; label: string };
type Extra = Record<string, any>;
type Item = { id: string; section: string; parent_id: string | null; title: string; note: string | null; score: number | null; score2: number | null; extra: Extra };
type Suggestion = { section: string; title: string; note?: string; basis: string; score?: number; score2?: number; parent?: string; extra?: Extra };
type Framework = {
  key: string; family: string; name: string; purpose: string; how: string; layout: 'quad' | 'matrix' | 'columns' | 'tree' | 'table';
  sections: Section[]; x_label: string | null; y_label: string | null; x_mid: number | null; y_mid: number | null;
  base: string; can_edit: boolean; can_refresh?: boolean; access?: 'full' | 'team' | 'view'; items: Item[]; suggestions: Suggestion[]; stale?: number;
};
type Draft = { id: string; section: string; parent_id: string; title: string; note: string; score: string; score2: string; extra: Extra };

const FAMILIES: { key: Summary['family']; name: string }[] = [
  { key: 'strategy', name: 'Strategy' }, { key: 'finance', name: 'Money and unit economics' }, { key: 'customers', name: 'Customers' },
  { key: 'operations', name: 'Operations and transformation' }, { key: 'problem', name: 'Problem solving' }, { key: 'people', name: 'People, change and risk' }
];

// What score and score2 mean in each framework (blank = not used)
const SCORES: Record<string, string[]> = {
  porter: ['Force strength (1-5)'], seven_s: ['Fit with the rest (1-5)'], value_chain: ['Cost a year'],
  balanced_scorecard: ['Current value', 'Target'], mece: ['Value'], kpi_tree: ['Value'], issue_tree: ['Value'],
  decision_tree: ['Payoff', 'Chance %'], pyramid: [], rca: [],
  pareto: ['Share of sales %', 'Running share %'], break_even: ['Amount a month'], ccc: ['Days'], clv: ['Value'], zbb: ['Cost a year'],
  abc_xyz: ['Sales value'], scenarios: ['Amount'], okr: ['Target'], journey: ['Value'], dupont: ['Value'], rfm: ['Bought (value)', 'Days since last'],
  fmea: ['Severity (1-10)', 'Occurrence (1-10)'], lean_wastes: ['Cost'], ansoff: ['Sales']
};
const scoreLabels = (fw: Framework): string[] => fw.layout === 'matrix' ? [fw.x_label || 'X', fw.y_label || 'Y'] : (SCORES[fw.key] || []);

const QUADRANTS: Record<string, [string, string, string, string]> = {
  // top-left, top-right, bottom-left, bottom-right
  bcg: ['Question marks', 'Stars', 'Dogs', 'Cash cows'],
  stakeholders: ['Keep satisfied', 'Manage closely', 'Watch', 'Keep informed'],
  risk_heatmap: ['Rare but severe', 'Act now', 'Accept', 'Frequent, smaller'],
  two_by_two: ['Watch', 'Act now', 'Fine', 'Protect'],
  ge_nine_box: ['Selective', 'Invest and grow', 'Harvest or exit', 'Selective']
};

const VRIO = [['v', 'Valuable'], ['r', 'Rare'], ['i', 'Hard to imitate'], ['o', 'Organised to use']] as const;
const vrioVerdict = (e: Extra) => !e.v ? 'Disadvantage' : !e.r ? 'Parity' : !e.i ? 'Short-term edge' : !e.o ? 'Edge not used' : 'Lasting edge';
const RACI = [['r', 'Responsible'], ['a', 'Accountable'], ['c', 'Consulted'], ['i', 'Informed']] as const;

const fmt = (v: number | null | undefined) => v === null || v === undefined ? '' : Math.abs(v) >= 1000 ? Math.round(v).toLocaleString() : String(Math.round(v * 100) / 100);

// Speed: frameworks already opened are kept in memory and in this tab's sessionStorage (per company), shown at once and
// refreshed quietly; hovering a framework in the list fetches it ahead; switching keeps the old board up until the new
// one arrives. The database side takes a few ms; nearly all the wait is the network round trip.
const memo = new Map<string, Framework>();
const inflight = new Map<string, Promise<Framework>>();
const KEEP = 'getly.toolkit.v1';
const readStore = (tenant: string): { list?: Summary[]; fws?: Record<string, Framework> } => {
  try { const v = JSON.parse(sessionStorage.getItem(`${KEEP}.${tenant}`) || '{}'); return v && typeof v === 'object' ? v : {}; } catch { return {}; }
};
const writeStore = (tenant: string, patch: { list?: Summary[]; fw?: Framework }) => {
  try {
    const v = readStore(tenant);
    if (patch.list) v.list = patch.list;
    if (patch.fw) v.fws = { ...(v.fws || {}), [patch.fw.key]: patch.fw };
    sessionStorage.setItem(`${KEEP}.${tenant}`, JSON.stringify(v));
  } catch { /* storage full or blocked: the page still works, just without the head start */ }
};
const cachedFw = (tenant: string, key: string): Framework | null => memo.get(`${tenant}|${key}`) || readStore(tenant).fws?.[key] || null;
const fetchFw = (tenant: string, key: string, force = false): Promise<Framework> => {
  const id = `${tenant}|${key}`;
  if (!force && inflight.has(id)) return inflight.get(id)!;
  const run = rpc<Framework>('analytics', 'framework', { p_key: key })
    .then((r) => { memo.set(id, r); writeStore(tenant, { fw: r }); return r; })
    .finally(() => { if (inflight.get(id) === run) inflight.delete(id); });
  inflight.set(id, run);
  return run;
};

export default function ToolkitPage() {
  return <AppShell><Toolkit /></AppShell>;
}

function Toolkit() {
  const account = useAccount();
  const router = useRouter();
  const [list, setList] = useState<Summary[] | null>(null);
  const [access, setAccess] = useState<{ access: 'full' | 'team' | 'view'; can_report: boolean } | null>(null);
  const [fw, setFw] = useState<Framework | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<Draft | null>(null);
  const busy = useSubmit();
  const key = typeof router.query.f === 'string' ? router.query.f : 'swot';

  const tenant = account?.tenantId || '';
  const current = useRef(key);
  current.current = key;
  const loadList = useCallback(() => rpc<{ frameworks: Summary[]; access: 'full' | 'team' | 'view'; can_report: boolean }>('analytics', 'frameworks')
    .then((r) => { setList(r.frameworks); setAccess({ access: r.access, can_report: r.can_report }); if (tenant) writeStore(tenant, { list: r.frameworks }); }).catch((err) => setError(err.message)), [tenant]);
  const loadFw = useCallback((force = false) => {
    if (!tenant) return;
    fetchFw(tenant, key, force).then((r) => { if (current.current === r.key) { setFw(r); setError(''); } })
      .catch((err) => { if (current.current === key) setError(err.message); });
  }, [tenant, key]);
  useEffect(() => {
    if (!tenant) return;
    const kept = readStore(tenant).list;
    if (kept) setList((l) => l || kept);
    loadList();
  }, [tenant, loadList]);
  useEffect(() => {
    if (!tenant || !router.isReady) return;
    const hit = cachedFw(tenant, key);
    if (hit) setFw(hit);
    loadFw();
  }, [tenant, router.isReady, key, loadFw]);
  const prefetch = (k: string) => { if (tenant && !memo.has(`${tenant}|${k}`)) fetchFw(tenant, k).catch(() => undefined); };

  const pick = (k: string) => router.push({ pathname: router.pathname, query: { f: k } }, undefined, { shallow: true });
  const reload = () => { loadFw(true); loadList(); };

  const save = async (row: Record<string, any>) => rpc<{ id: string }>('analytics', 'framework_item_save', { p_row: { framework: key, ...row } });

  const saveDraft = () => busy.run(async () => {
    if (!draft) return;
    try { await save(draft); toast.success('Saved'); setDraft(null); reload(); }
    catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const remove = (id: string) => busy.run(async () => {
    if (!(await confirmDialog('Remove this item and anything under it?'))) return;
    try { await rpc('analytics', 'framework_item_delete', { p_id: id }); toast.success('Removed'); setDraft(null); reload(); }
    catch (err: any) { toast.error('Not removed', { detail: err.message }); }
  });

  // Suggestions not yet kept
  const open = useMemo(() => {
    if (!fw) return [];
    const have = new Set(fw.items.map((i) => `${i.section}|${i.title}`));
    return fw.suggestions.filter((s) => !have.has(`${s.section}|${s.title}`));
  }, [fw]);

  const keep = (list: Suggestion[]) => busy.run(async () => {
    if (!fw) return;
    const ids = new Map(fw.items.map((i) => [i.title, i.id]));
    try {
      for (const s of list) {
        const r = await save({ section: s.section, title: s.title, note: s.note || '', score: s.score ?? '', score2: s.score2 ?? '',
          extra: { ...(s.extra || {}), auto: true }, parent_id: s.parent ? ids.get(s.parent) || '' : '' });
        ids.set(s.title, r.id);
      }
      toast.success(list.length === 1 ? 'Added' : `Added ${list.length}`);
      reload();
    } catch (err: any) { toast.error('Not added', { detail: err.message }); reload(); }
  });

  // Items the rules added earlier but that today's rules would place differently (977d); typed items are never touched
  const refreshAuto = () => busy.run(async () => {
    try {
      const r = await rpc<{ updated?: number; removed: number; added: number }>('analytics', 'framework_refresh_auto', { p_key: key });
      toast.success(`Refreshed from today's books: ${r.updated || 0} updated, ${r.added} added, ${r.removed} removed. Items you typed are unchanged.`);
      reload();
    } catch (err: any) { toast.error('Not refreshed', { detail: err.message }); }
  });

  const edit = (i: Item) => fw?.can_edit && setDraft({
    id: i.id, section: i.section, parent_id: i.parent_id || '', title: i.title, note: i.note || '',
    score: i.score?.toString() ?? '', score2: i.score2?.toString() ?? '', extra: { ...i.extra }
  });
  const add = (section: string, parent_id = '') => setDraft({ id: '', section, parent_id, title: '', note: '', score: '', score2: '', extra: {} });

  const picked = list?.find((x) => x.key === key);
  // the old board stays up (dimmed, not clickable) until the newly picked framework arrives
  const stale = !!fw && fw.key !== key;

  return (
    <div className="stack">
      <AnalyticsNav />
      <div className="page-head">
        <div>
          <h1>Consulting toolkit</h1>
          <p className="muted">{access && access.access !== 'full'
            ? 'The people-and-process boards your team works on together. Boards built from the books are for the owner, admins and accountants.'
            : `${list?.length || 49} frameworks consultants use, started from your own books. Keep what fits, add what you know.`}</p>
        </div>
        <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
          {access?.can_report && <Link className="btn ghost" href={`/dashboard/analytics/framework-report?f=${key}`}>Report on this framework</Link>}
          {access?.can_report && <Link className="btn ghost" href="/dashboard/analytics/framework-report?f=all">Board pack</Link>}
          {access?.can_report && <Link className="btn" href="/dashboard/analytics/strategic-review">Strategic Review</Link>}
        </span>
      </div>

      <label className={f.mobilePick}>Framework
        <select value={key} onChange={(e) => pick(e.target.value)}>
          {FAMILIES.map((fam) => (
            <optgroup key={fam.key} label={fam.name}>
              {(list || []).filter((x) => x.family === fam.key).map((x) => <option key={x.key} value={x.key}>{x.name}{x.items ? ` (${x.items})` : ''}</option>)}
            </optgroup>
          ))}
        </select>
      </label>

      <div className={f.layout}>
        <nav className={f.picker} aria-label="Frameworks">
          {FAMILIES.map((fam) => (
            <div key={fam.key} className={f.family}>
              <p className={f.familyName}>{fam.name}</p>
              {(list || []).filter((x) => x.family === fam.key).map((x) => (
                <button key={x.key} type="button" className={`${f.pick} ${x.key === key ? f.on : ''}`} aria-current={x.key === key ? 'page' : undefined} onClick={() => pick(x.key)} onMouseEnter={() => prefetch(x.key)} onFocus={() => prefetch(x.key)}>
                  <span>{x.name}</span>{x.items > 0 && <span className={f.count}>{x.items}</span>}
                </button>
              ))}
            </div>
          ))}
        </nav>

        <div className="stack">
          {error && <ErrorNotice message={error} onRetry={reload} />}
          {!fw ? (!error && <Card title={picked?.name || 'Loading'}><p className="muted">Working it out from your books…</p></Card>) : (
            <div className={`stack ${stale ? f.dim : ''}`} aria-busy={stale}>
              <div className={f.head}>
                <h2>{stale ? `${picked?.name || 'Loading'}…` : fw.name}</h2>
                <p className={f.purpose}>{stale ? picked?.purpose : fw.purpose}</p>
                {!stale && <p className={f.how}>{fw.how}</p>}
              </div>

              <Card title="Your board" aside={fw.can_edit && fw.layout !== 'quad' && fw.layout !== 'columns' && (
                <button type="button" className="btn ghost small" onClick={() => add(fw.sections[0].key)}>Add {fw.layout === 'tree' ? 'top item' : 'item'}</button>)}>
                {!!fw.stale && fw.can_refresh && (
                  <div className={f.stale} role="status">
                    <span className="small">{fw.stale} item{fw.stale === 1 ? ' was' : 's were'} added from older numbers; today's books say something different. Items you typed yourself stay as they are.</span>
                    <button type="button" className="btn small" disabled={busy.busy} onClick={refreshAuto}>{busy.busy ? 'Refreshing…' : 'Refresh from today’s rules'}</button>
                  </div>
                )}
                <Board fw={fw} onEdit={edit} onAdd={add} />
              </Card>

              <Card title="Suggested from your books" aside={fw.can_edit && open.length > 1 && (
                <button type="button" className="btn small" disabled={busy.busy} onClick={() => keep(open)}>{busy.busy ? 'Adding…' : `Add all ${open.length}`}</button>)}>
                {open.length === 0 ? (
                  <p className="muted small">{fw.suggestions.length ? 'Everything suggested is on your board.' : 'Nothing to suggest yet. This one needs what you know: add items on the board above. Suggestions appear as invoices, bills and the ledger fill up.'}</p>
                ) : (
                  <ul className={f.suggest}>
                    {open.map((s, n) => (
                      <li key={`${s.section}${s.title}${n}`} className={f.suggestRow}>
                        <div>
                          <b className="small">{s.title}</b>
                          {(s.score !== undefined || s.score2 !== undefined) && <span className="small muted"> · {[s.score, s.score2].filter((v) => v !== undefined).map((v) => fmt(v)).join(' / ')}</span>}
                          {s.note && <div className="small">{s.note}</div>}
                          <div className={f.where}>{fw.sections.find((x) => x.key === s.section)?.label || s.section}{s.parent ? ` · under “${s.parent}”` : ''} · {s.basis}</div>
                        </div>
                        {fw.can_edit && <button type="button" className="btn ghost small" disabled={busy.busy} onClick={() => keep([s])}>Add</button>}
                      </li>
                    ))}
                  </ul>
                )}
                <p className="muted small" style={{ marginTop: 12 }}>Worked out by fixed rules from your ledger, invoices, bills, team, the competitors and market facts you entered, and your country pack. Nothing is looked up outside and no AI is used.</p>
              </Card>
            </div>
          )}
        </div>
      </div>

      {fw && (
        <Drawer open={!!draft} title={draft?.id ? 'Edit item' : 'Add item'} subtitle={fw.name} onClose={() => setDraft(null)}
          footer={draft && (
            <div className="form-actions" style={{ marginTop: 0 }}>
              <button type="button" className="btn" disabled={!draft.title.trim() || busy.busy} onClick={saveDraft}>{busy.busy ? 'Saving…' : 'Save'}</button>
              {draft.id && <button type="button" className="btn ghost" disabled={busy.busy} onClick={() => remove(draft.id)}>Remove</button>}
            </div>
          )}>
          {draft && <ItemForm fw={fw} draft={draft} setDraft={setDraft} />}
        </Drawer>
      )}
    </div>
  );
}

function ItemForm({ fw, draft, setDraft }: { fw: Framework; draft: Draft; setDraft: (d: Draft) => void }) {
  const set = (k: keyof Draft, v: any) => setDraft({ ...draft, [k]: v });
  const setX = (k: string, v: any) => setDraft({ ...draft, extra: { ...draft.extra, [k]: v } });
  const labels = scoreLabels(fw);
  // a tree item cannot sit under itself or anything below it
  const below = new Set<string>();
  if (draft.id) {
    const walk = (id: string) => { below.add(id); fw.items.filter((i) => i.parent_id === id).forEach((i) => walk(i.id)); };
    walk(draft.id);
  }
  return (
    <div className="stack">
      {fw.sections.length > 1 && (
        <label>Where
          <select value={draft.section} onChange={(e) => set('section', e.target.value)}>
            {fw.sections.map((s) => <option key={s.key} value={s.key}>{s.label}</option>)}
          </select>
        </label>
      )}
      {fw.layout === 'tree' && (
        <label>Sits under
          <select value={draft.parent_id} onChange={(e) => set('parent_id', e.target.value)}>
            <option value="">Nothing (top level)</option>
            {fw.items.filter((i) => !below.has(i.id)).map((i) => <option key={i.id} value={i.id}>{i.title}</option>)}
          </select>
        </label>
      )}
      <label>Title<input value={draft.title} maxLength={300} autoFocus onChange={(e) => set('title', e.target.value)} /></label>
      <label>Note<textarea value={draft.note} maxLength={2000} onChange={(e) => set('note', e.target.value)} /></label>
      {labels.length > 0 && (
        <div className="form-grid">
          {labels[0] && <label>{labels[0]}<input type="number" step="any" value={draft.score} onChange={(e) => set('score', e.target.value)} /></label>}
          {labels[1] && <label>{labels[1]}<input type="number" step="any" value={draft.score2} onChange={(e) => set('score2', e.target.value)} /></label>}
        </div>
      )}
      {fw.key === 'vrio' && (
        <fieldset className={f.checks} style={{ border: 0, padding: 0, margin: 0 }}>
          {VRIO.map(([k, l]) => <label key={k}><input type="checkbox" checked={!!draft.extra[k]} onChange={(e) => setX(k, e.target.checked)} />{l}</label>)}
          <span className={f.verdict}>{vrioVerdict(draft.extra)}</span>
        </fieldset>
      )}
      {fw.key === 'fmea' && (
        <label>Detection (1 easy to spot, 10 hidden)<input type="number" min={1} max={10} value={draft.extra.d ?? ''} onChange={(e) => setX('d', e.target.value === '' ? null : Number(e.target.value))} /></label>
      )}
      {fw.key === 'raci' && (
        <div className="form-grid">
          {RACI.map(([k, l]) => <label key={k}>{l}<input value={draft.extra[k] || ''} maxLength={200} placeholder={k === 'a' ? 'Exactly one person' : 'Names, comma separated'} onChange={(e) => setX(k, e.target.value)} /></label>)}
        </div>
      )}
    </div>
  );
}

function ItemCard({ i, fw, onEdit, extra }: { i: Item; fw: Framework; onEdit: (i: Item) => void; extra?: React.ReactNode }) {
  const labels = scoreLabels(fw);
  const money_ = fw.key === 'value_chain' || fw.key === 'mece' || fw.key === 'kpi_tree' || fw.key === 'decision_tree';
  const show = (v: number | null) => v === null ? '' : money_ && Math.abs(v) >= 100 ? money(v, fw.base) : fmt(v);
  const nums = [labels[0] && i.score !== null ? show(i.score) : '', labels[1] && i.score2 !== null ? `${fw.key === 'decision_tree' ? '' : '/ '}${fmt(i.score2)}${fw.key === 'decision_tree' ? '%' : ''}` : ''].filter(Boolean).join(' ');
  const body = (
    <>
      <span className={f.itemTitle}><span>{i.title}</span>{nums && <span className={f.num}>{nums}</span>}</span>
      {i.note && <span className={f.itemNote}>{i.note}</span>}
      {extra}
    </>
  );
  return fw.can_edit ? <button type="button" className={f.item} onClick={() => onEdit(i)}>{body}</button> : <div className={f.item}>{body}</div>;
}

function Board({ fw, onEdit, onAdd }: { fw: Framework; onEdit: (i: Item) => void; onAdd: (section: string, parent?: string) => void }) {
  if (fw.layout === 'quad' || fw.layout === 'columns') {
    return (
      <div className={fw.layout === 'quad' ? f.quad : f.cols}>
        {fw.sections.map((s) => {
          const mine = fw.items.filter((i) => i.section === s.key);
          return (
            <section key={s.key} className={f.box} aria-label={s.label}>
              <div className={f.boxHead}>
                <h3>{s.label}</h3>
                {fw.can_edit && <button type="button" className="btn ghost small" onClick={() => onAdd(s.key)} aria-label={`Add to ${s.label}`}>Add</button>}
              </div>
              {mine.length === 0 ? <p className={f.empty}>Nothing yet</p> : (
                <ul className={f.items}>{mine.map((i) => <li key={i.id}><ItemCard i={i} fw={fw} onEdit={onEdit} /></li>)}</ul>
              )}
            </section>
          );
        })}
      </div>
    );
  }
  if (fw.layout === 'matrix') return <Matrix fw={fw} onEdit={onEdit} />;
  if (fw.layout === 'tree') return <Tree fw={fw} onEdit={onEdit} onAdd={onAdd} />;
  return <Table fw={fw} onEdit={onEdit} />;
}

function Matrix({ fw, onEdit }: { fw: Framework; onEdit: (i: Item) => void }) {
  const pts = fw.items.filter((i) => i.score !== null && i.score2 !== null);
  const xm = Number(fw.x_mid ?? 0); const ym = Number(fw.y_mid ?? 0);
  const nine = fw.key === 'ge_nine_box';
  const range = (vals: number[], mid: number, lo?: number, hi?: number): [number, number] => {
    if (lo !== undefined && hi !== undefined) return [lo, hi];
    const min = Math.min(mid, ...vals); const max = Math.max(mid, ...vals);
    // a measure that cannot go below zero (share, days late) starts at zero instead of leaving an empty left half
    if (min >= 0) return [-Math.max(max, mid * 2, 1) * 0.04, Math.max(max, mid * 2) * 1.08 || 1];
    const span = Math.max(max - mid, mid - min, 1) * 1.15;
    return [mid - span, mid + span];
  };
  const [x0, x1] = range(pts.map((p) => Number(p.score)), xm, nine ? 1 : undefined, nine ? 9 : undefined);
  const [y0, y1] = range(pts.map((p) => Number(p.score2)), ym, nine ? 1 : undefined, nine ? 9 : undefined);
  const px = (v: number) => `${Math.min(96, Math.max(4, ((v - x0) / (x1 - x0)) * 100))}%`;
  const py = (v: number) => `${Math.min(96, Math.max(4, ((v - y0) / (y1 - y0)) * 100))}%`;
  const q = QUADRANTS[fw.key] || ['', '', '', ''];
  const sx = nine ? [11 / 3, 19 / 3] : [xm];
  const sy = nine ? [11 / 3, 19 / 3] : [ym];
  const midX = ((xm - x0) / (x1 - x0)) * 100; const midY = ((ym - y0) / (y1 - y0)) * 100;

  // Every dot gets a number (matching the table below). Dots on the same spot are fanned out a little, and a name is
  // printed only where it has room: biggest items first, skipping any label that would cover one already placed.
  const cx = (v: number) => Math.min(96, Math.max(4, ((v - x0) / (x1 - x0)) * 100));
  const cy = (v: number) => Math.min(96, Math.max(4, ((v - y0) / (y1 - y0)) * 100));
  const spots = new Map<string, number>();
  pts.forEach((p) => { const k = `${cx(Number(p.score)).toFixed(1)}|${cy(Number(p.score2)).toFixed(1)}`; spots.set(k, (spots.get(k) || 0) + 1); });
  const seen = new Map<string, number>();
  const placed = pts.map((p, idx) => {
    let x = cx(Number(p.score)); let y = cy(Number(p.score2));
    const k = `${x.toFixed(1)}|${y.toFixed(1)}`; const m = spots.get(k) || 1;
    if (m > 1) {
      const j = seen.get(k) || 0; seen.set(k, j + 1);
      const a = (2 * Math.PI * j) / m;
      x = Math.min(97, Math.max(3, x + Math.cos(a) * Math.min(6, 1.5 * m)));
      y = Math.min(96, Math.max(4, y + Math.sin(a) * Math.min(9, 2.4 * m)));
    }
    return { p, n: idx + 1, x, y, label: false, left: x > 72 };
  });
  // push apart any dots still touching: step up or down the y axis until each sits clear of the ones before it
  const near = (a: { x: number; y: number }, b: { x: number; y: number }) => Math.abs(a.x - b.x) < 3.4 && Math.abs(a.y - b.y) < 5.5;
  [...placed].sort((a, b) => a.x - b.x).forEach((d, i, arr) => {
    const y0d = d.y;
    for (let k = 1; k < 16 && arr.slice(0, i).some((o) => near(o, d)); k++) {
      d.y = Math.min(96, Math.max(4, y0d + (k % 2 ? 1 : -1) * Math.ceil(k / 2) * 6));
    }
  });
  const boxes: [number, number, number, number][] = [];
  [...placed].sort((a, b) => Math.abs(Number(b.p.score)) - Math.abs(Number(a.p.score))).forEach((d) => {
    const w = 24; const h = 7;
    const box: [number, number, number, number] = d.left ? [d.x - w - 2, d.y - h / 2, d.x - 2, d.y + h / 2] : [d.x + 2, d.y - h / 2, d.x + w + 2, d.y + h / 2];
    const hits = boxes.some((b) => box[0] < b[2] && box[2] > b[0] && box[1] < b[3] && box[3] > b[1])
      || placed.some((o) => o !== d && o.x > box[0] && o.x < box[2] && o.y > box[1] && o.y < box[3]);
    if (!hits) { d.label = true; boxes.push(box); }
  });
  const numberOf = new Map(placed.map((d) => [d.p.id, d.n]));
  return (
    <div className="stack">
      <div className={f.matrixWrap}>
        <span className={f.yLabel}>{fw.y_label}</span>
        <div className={f.matrix} role="img" aria-label={`${fw.name}: ${pts.length} item(s) placed`}>
          {nine ? (
            <>
              {/* thirds of the 1-9 scale: invest = the three top-right cells, harvest = the three bottom-left cells */}
              <div className={`${f.zone} ${f.good}`} style={{ left: '33.33%', right: 0, top: 0, height: '33.33%', justifyContent: 'flex-end' }}>{q[1]}</div>
              <div className={`${f.zone} ${f.good}`} style={{ left: '66.67%', right: 0, top: '33.33%', height: '33.33%' }} />
              <div className={`${f.zone} ${f.bad}`} style={{ left: 0, width: '66.67%', bottom: 0, height: '33.33%', alignItems: 'flex-end' }}>{q[2]}</div>
              <div className={`${f.zone} ${f.bad}`} style={{ left: 0, width: '33.33%', bottom: '33.33%', height: '33.33%' }} />
            </>
          ) : (
            <>
              <div className={f.zone} style={{ left: 0, width: `${midX}%`, top: 0, height: `${100 - midY}%` }}>{q[0]}</div>
              <div className={`${f.zone} ${fw.key === 'two_by_two' ? f.bad : f.good}`} style={{ left: `${midX}%`, right: 0, top: 0, height: `${100 - midY}%`, justifyContent: 'flex-end' }}>{q[1]}</div>
              <div className={`${f.zone} ${fw.key === 'bcg' ? f.bad : ''}`} style={{ left: 0, width: `${midX}%`, bottom: 0, height: `${midY}%`, alignItems: 'flex-end' }}>{q[2]}</div>
              <div className={f.zone} style={{ left: `${midX}%`, right: 0, bottom: 0, height: `${midY}%`, alignItems: 'flex-end', justifyContent: 'flex-end' }}>{q[3]}</div>
            </>
          )}
          {sx.map((v) => <div key={`x${v}`} className={f.split} style={{ left: px(v), top: 0, bottom: 0, width: 1 }} />)}
          {sy.map((v) => <div key={`y${v}`} className={f.split} style={{ bottom: py(v), left: 0, right: 0, height: 1 }} />)}
          {placed.map(({ p, n, x, y, label, left }) => (
            <button key={p.id} type="button" className={`${f.dot} ${p.extra?.new ? f.ghost : ''} ${left ? f.flip : ''}`} style={{ left: `${x}%`, bottom: `${y}%` }}
              title={`${n}. ${p.title}: ${fmt(p.score)} / ${fmt(p.score2)}${p.extra?.new ? ' (new, too early to measure growth)' : ''}`}
              aria-label={`${n}. ${p.title}`} onClick={() => fw.can_edit && onEdit(p)}>
              <i aria-hidden="true">{n}</i>{label && <span aria-hidden="true">{p.title}</span>}
            </button>
          ))}
        </div>
        <span className={f.xLabel}>{fw.x_label}</span>
      </div>
      {pts.some((p) => p.extra?.new) && <p className="muted small">Dashed dots are new lines with no earlier sales to compare, so they sit on the middle line until there is a year of history.</p>}
      {fw.items.length === 0 ? <p className="muted small">Nothing placed yet. Add the suggestions below or your own items.</p> : (
        <div className="table-wrap"><table>
          <thead><tr><th className="num">#</th><th>Item</th><th className="num">{fw.x_label}</th><th className="num">{fw.y_label}</th><th>Note</th></tr></thead>
          <tbody>{fw.items.map((i) => (
            <tr key={i.id} onClick={() => fw.can_edit && onEdit(i)} style={fw.can_edit ? { cursor: 'pointer' } : undefined}>
              <td className="num muted">{numberOf.get(i.id) ?? ''}</td><td>{i.title}</td><td className="num">{fmt(i.score)}</td><td className="num">{fmt(i.score2)}</td><td className="wrap small muted">{i.note}</td>
            </tr>))}
          </tbody>
        </table></div>
      )}
    </div>
  );
}

function Tree({ fw, onEdit, onAdd }: { fw: Framework; onEdit: (i: Item) => void; onAdd: (section: string, parent?: string) => void }) {
  const kids = (id: string | null) => fw.items.filter((i) => (i.parent_id || null) === id);
  const ids = new Set(fw.items.map((i) => i.id));
  const roots = fw.items.filter((i) => !i.parent_id || !ids.has(i.parent_id));
  // decision tree: expected value = sum of chance x (payoff or the child's own expected value)
  const ev = (i: Item): number | null => {
    const c = kids(i.id);
    if (!c.length) return i.score;
    const chanced = c.filter((x) => x.score2 !== null);
    if (chanced.length) return chanced.reduce((s, x) => s + (Number(x.score2) / 100) * Number(ev(x) ?? 0), 0);
    const vals = c.map(ev).filter((v): v is number => v !== null);
    return vals.length ? Math.max(...vals) : null;
  };
  const check = (i: Item) => {
    const c = kids(i.id);
    if (!c.length) return null;
    if (fw.key === 'decision_tree') {
      const v = ev(i);
      const chanced = c.filter((x) => x.score2 !== null);
      const total = chanced.reduce((s, x) => s + Number(x.score2), 0);
      return (
        <span className={f.check}>
          {v !== null && `Expected value ${money(v, fw.base)}`}
          {chanced.length > 0 && Math.round(total) !== 100 && <span className={`${f.check} ${f.off}`}> · chances add to {Math.round(total)}%, not 100%</span>}
        </span>
      );
    }
    if ((fw.key === 'mece' || fw.key === 'kpi_tree') && i.score !== null) {
      const sums = c.filter((x) => x.score !== null && !x.extra?.op);
      if (!sums.length) return null;
      const total = sums.reduce((s, x) => s + Number(x.score) * (x.extra?.sign === -1 ? -1 : 1), 0);
      const ok = Math.abs(total - Number(i.score)) <= Math.max(1, Math.abs(Number(i.score)) * 0.005);
      return <span className={`${f.check} ${ok ? f.ok : f.off}`}>{ok ? 'Parts add up' : `Parts add to ${money(total, fw.base)}, ${money(Number(i.score) - total, fw.base)} unexplained`}</span>;
    }
    return null;
  };
  const node = (i: Item, depth: number): React.ReactNode => (
    <li key={i.id}>
      <ItemCard i={i} fw={fw} onEdit={onEdit} extra={check(i)} />
      {fw.can_edit && depth < 6 && <button type="button" className="btn ghost small" style={{ marginTop: 4 }} onClick={() => onAdd(fw.sections[0].key, i.id)}>
        {fw.key === 'rca' ? 'Why?' : 'Add under'}</button>}
      {kids(i.id).length > 0 && <ul>{kids(i.id).map((c) => node(c, depth + 1))}</ul>}
    </li>
  );
  if (!roots.length) return <p className="muted small">Nothing yet. Start with the suggestions below or add a top item.</p>;
  return <ul className={f.tree}>{roots.map((r) => node(r, 0))}</ul>;
}

function Table({ fw, onEdit }: { fw: Framework; onEdit: (i: Item) => void }) {
  if (!fw.items.length) return <p className="muted small">Nothing yet. Add the suggestions below or your own.</p>;
  if (fw.key === 'fmea') {
    // risk priority number = severity x occurrence x detection; highest first
    const rows = fw.items.map((i) => ({ i, d: Number(i.extra?.d) || null, rpn: (i.score || 0) * (i.score2 || 0) * (Number(i.extra?.d) || 0) })).sort((a, b) => b.rpn - a.rpn);
    return (
      <div className="table-wrap"><table>
        <thead><tr><th>Failure mode</th><th className="num">Severity</th><th className="num">Occurrence</th><th className="num">Detection</th><th className="num">Risk priority</th></tr></thead>
        <tbody>{rows.map(({ i, d, rpn }) => (
          <tr key={i.id} onClick={() => fw.can_edit && onEdit(i)} style={fw.can_edit ? { cursor: 'pointer' } : undefined}>
            <td className="wrap"><b>{i.title}</b>{i.note && <div className="small muted">{i.note}</div>}</td>
            <td className="num">{fmt(i.score) || '—'}</td><td className="num">{fmt(i.score2) || '—'}</td><td className="num">{d ?? '—'}</td>
            <td className="num"><span className={`${f.verdict} ${rpn >= 200 ? '' : f.good}`} style={rpn >= 200 ? { color: 'var(--danger)' } : undefined}>{rpn || '—'}</span></td>
          </tr>
        ))}</tbody>
      </table></div>
    );
  }
  const cols: readonly (readonly [string, string])[] = fw.key === 'vrio' ? VRIO : RACI;
  return (
    <div className="table-wrap"><table>
      <thead><tr><th>{fw.sections[0].label}</th>{cols.map(([k, l]) => <th key={k}>{l}</th>)}<th>{fw.key === 'vrio' ? 'Result' : 'Check'}</th></tr></thead>
      <tbody>{fw.items.map((i) => {
        const e = i.extra || {};
        const verdict = fw.key === 'vrio' ? vrioVerdict(e) : !String(e.a || '').trim() ? 'Needs one A' : String(e.a).includes(',') ? 'Only one A' : !String(e.r || '').trim() ? 'Needs an R' : 'OK';
        const good = verdict === 'Lasting edge' || verdict === 'OK';
        return (
          <tr key={i.id} onClick={() => fw.can_edit && onEdit(i)} style={fw.can_edit ? { cursor: 'pointer' } : undefined}>
            <td className="wrap"><b>{i.title}</b>{i.note && <div className="small muted">{i.note}</div>}</td>
            {cols.map(([k]) => <td key={k} className="wrap small">{fw.key === 'vrio' ? (e[k] ? 'Yes' : '—') : (e[k] || '—')}</td>)}
            <td><span className={`${f.verdict} ${good ? f.good : ''}`}>{verdict}</span></td>
          </tr>
        );
      })}</tbody>
    </table></div>
  );
}
