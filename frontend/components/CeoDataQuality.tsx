import Link from 'next/link';
import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { money } from '@/lib/planning';
import c from '@/styles/ceo.module.css';

// Migration 1653: quality of the records themselves (customers, suppliers, items, employees, accounts, invoices, bills),
// where each headline figure comes from, and governance (retention, who can export, export and deletion logs).
// Each part hides itself if its function is missing or refuses, so the page is unchanged until 1653 is applied.

type Failing = { id: string; label: string; link: string; issues: string[]; origin?: 'sample' | 'imported'; amount?: number };
type Entity = { key: string; label: string; total: number; passing: number; sample: number; imported: number; score: number | null;
  checks: Record<string, number>; failing: Failing[] };
type Quality = { score: number | null; records: number; passing: number; money_visible: boolean; base?: string; tax_check: string; entities: Entity[]; checked_at: string };
type Lineage = { metric: string; label: string; base: string; as_of: string; value: number | null; ceo_figure?: number; matches?: boolean;
  tables: string[]; filters: string; note?: string; accounts: { code: string; name: string; type: string; amount: number }[];
  documents: Record<string, any>[]; document_count: number; origin_split: Record<string, number> };
type GovEntity = { key: string; label: string; export_permission: string;
  retention: { record_type: string; period: string; end_action: string | null; legal_hold: boolean | null }[];
  can_export: { email: string; role: string; why: string }[];
  exports: { count: number; recent: { at: string; by: string | null; format: string; rows: number }[] };
  deletions: { count: number; recent: { at: string; by: string | null; record: string | null }[] } };
type Gov = { entities: GovEntity[]; disposals_logged: number };

const FIGURES: [string, string][] = [['revenue_30d', 'Sales, 30 days'], ['ar_outstanding', 'Customers owe you'], ['cash_balance', 'Cash'],
  ['ap_outstanding', 'You owe suppliers'], ['gross_margin_90d', 'Gross margin']];
const ORIGIN: Record<string, string> = { own: 'Your records', sample: 'Sample', imported: 'Imported', estimate: 'Estimate (no exchange rate)' };
const day = (s: string) => new Date(s).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' });

function OriginTag({ o }: { o?: string }) {
  if (!o || o === 'own') return null;
  return <span className={`badge ${o === 'sample' ? 'pending' : 'info'}`} style={{ marginLeft: 6 }}>{ORIGIN[o] ?? o}</span>;
}

export default function CeoDataQuality() {
  const [q, setQ] = useState<Quality | null>(null);
  const [gov, setGov] = useState<Gov | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const [fig, setFig] = useState<string | null>(null);
  const [lin, setLin] = useState<Lineage | null>(null);
  const [linErr, setLinErr] = useState(false);
  const [showGov, setShowGov] = useState(false);

  useEffect(() => {
    rpc<Quality>('analytics', 'data_quality').then(setQ).catch(() => setQ(null));
    rpc<Gov>('analytics', 'data_governance').then(setGov).catch(() => setGov(null));
    rpc<Lineage>('analytics', 'figure_lineage', { p_metric: 'revenue_30d' }).then(() => setLinErr(false)).catch(() => setLinErr(true));
  }, []);

  const pick = (m: string) => {
    if (fig === m) { setFig(null); setLin(null); return; }
    setFig(m); setLin(null);
    rpc<Lineage>('analytics', 'figure_lineage', { p_metric: m }).then(setLin).catch(() => { setFig(null); setLin(null); });
  };

  if (!q) return null;
  const amt = (v: number | undefined, base?: string) => (q.money_visible && v != null ? money(v, base ?? q.base ?? '') : null);

  return (
    <section className="card" aria-label="Record quality and where numbers come from">
      <div className={c.sectionHead}>
        <h2 style={{ margin: 0, fontSize: 'var(--text-md)' }}>
          Are your records complete? <span style={{ fontWeight: 700 }}>{q.score ?? '-'}{q.score != null ? ' / 100' : ''}</span>
        </h2>
        <span className="muted small">{q.passing} of {q.records} records pass every check, rules only</span>
      </div>
      <table className="table" style={{ marginTop: 10 }}>
        <thead><tr><th>Records</th><th>Pass</th><th>Score</th><th>Sample</th><th>Imported</th><th /></tr></thead>
        <tbody>
          {q.entities.map((e) => (
            <tr key={e.key}>
              <td>{e.label}</td>
              <td>{e.passing} / {e.total}</td>
              <td>{e.score ?? '-'}</td>
              <td>{e.sample || ''}</td>
              <td>{e.imported || ''}</td>
              <td>{e.failing.length > 0 && <button type="button" className="link" onClick={() => setOpen(open === e.key ? null : e.key)}>{open === e.key ? 'Hide' : `${e.total - e.passing} to fix`}</button>}</td>
            </tr>
          ))}
        </tbody>
      </table>
      {open && (() => {
        const e = q.entities.find((x) => x.key === open);
        if (!e) return null;
        return (
          <div style={{ marginTop: 8 }}>
            <p className="muted small" style={{ margin: '0 0 6px' }}>{Object.entries(e.checks).map(([k, n]) => `${k}: ${n}`).join(' · ')}</p>
            <ul className={c.history}>
              {e.failing.map((f) => (
                <li key={f.id} style={{ display: 'grid', gridTemplateColumns: '1fr auto', gap: 8 }}>
                  <span><b>{f.label}</b><OriginTag o={f.origin} /> <span className="muted small">{f.issues.join(', ')}</span>{amt(f.amount) && f.amount ? <span className="small"> · open {amt(f.amount)}</span> : null}</span>
                  <Link className="btn ghost small" href={f.link}>Fix</Link>
                </li>
              ))}
            </ul>
            {e.total - e.passing > e.failing.length && <p className="muted small">Showing the first {e.failing.length}.</p>}
          </div>
        );
      })()}
      <p className="muted small" style={{ margin: '8px 0 0' }}>{q.tax_check}</p>

      {!linErr && q.money_visible && (
        <div style={{ marginTop: 14 }}>
          <h3 style={{ margin: '0 0 6px', fontSize: 'var(--text-sm)' }}>Where do the headline numbers come from?</h3>
          <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
            {FIGURES.map(([k, label]) => (
              <button key={k} type="button" className={`btn small ${fig === k ? '' : 'ghost'}`} onClick={() => pick(k)}>{label}</button>
            ))}
          </div>
          {fig && !lin && <p className="muted small">Loading…</p>}
          {lin && (
            <div style={{ marginTop: 8 }}>
              <p className="small" style={{ margin: 0 }}>
                <b>{lin.label}: {lin.metric === 'gross_margin_90d' ? `${lin.value ?? '-'}%` : money(lin.value ?? 0, lin.base)}</b>
                {lin.ceo_figure != null && <span className="muted"> · CEO view shows {lin.metric === 'gross_margin_90d' ? `${lin.ceo_figure}%` : money(lin.ceo_figure, lin.base)} {lin.matches ? '(same)' : '(different)'}</span>}
              </p>
              <p className="muted small" style={{ margin: '4px 0' }}>{lin.filters}. Tables: {lin.tables.join(', ')}.</p>
              {lin.note && <p className="small" style={{ margin: '4px 0' }}>{lin.note}</p>}
              <p className="small" style={{ margin: '4px 0' }}>
                {Object.entries(lin.origin_split).map(([o, v]) => `${ORIGIN[o] ?? o}: ${money(v, lin.base)}`).join(' · ') || 'No records behind this figure.'}
              </p>
              {lin.accounts.length > 0 && (
                <p className="muted small" style={{ margin: '4px 0' }}>Accounts: {lin.accounts.map((a) => `${a.code} ${a.name} ${money(a.amount, lin.base)}`).join(' · ')}</p>
              )}
              <ul className={c.history}>
                {lin.documents.slice(0, 25).map((d, i) => (
                  <li key={i} style={{ display: 'grid', gridTemplateColumns: '1fr auto', gap: 8 }}>
                    <span>{d.entry ?? d.ref ?? '-'} <span className="muted small">{d.date ?? d.due ?? ''} {d.source ?? d.who ?? ''}</span><OriginTag o={d.origin} /></span>
                    <span style={{ display: 'flex', gap: 8, alignItems: 'center' }}><span className="small">{money(d.amount, lin.base)}</span><Link className="btn ghost small" href={d.link}>Open</Link></span>
                  </li>
                ))}
              </ul>
              <p className="muted small">{lin.document_count} documents behind this figure{lin.document_count > 25 ? ', largest 25 shown' : ''}.</p>
            </div>
          )}
        </div>
      )}

      {gov && (
        <div style={{ marginTop: 14 }}>
          <button type="button" className="link" onClick={() => setShowGov(!showGov)}>{showGov ? 'Hide data governance' : 'Data governance: retention, who can export, exports and deletions'}</button>
          {showGov && (
            <table className="table" style={{ marginTop: 8 }}>
              <thead><tr><th>Records</th><th>Retention rule</th><th>Can export</th><th>Exports logged</th><th>Deletions logged</th></tr></thead>
              <tbody>
                {gov.entities.map((g) => (
                  <tr key={g.key}>
                    <td>{g.label}</td>
                    <td className="small">{g.retention.length ? g.retention.map((r) => `${r.record_type}: ${r.period}${r.end_action ? `, then ${r.end_action}` : ''}${r.legal_hold ? ' (legal hold)' : ''}`).join('; ') : <span className="muted">None defined</span>}</td>
                    <td className="small">{g.can_export.map((m) => `${m.email} (${m.role})`).join(', ') || <span className="muted">Nobody</span>}</td>
                    <td className="small">{g.exports.count}{g.exports.recent[0] ? ` · last ${day(g.exports.recent[0].at)}${g.exports.recent[0].by ? ` by ${g.exports.recent[0].by}` : ''}` : ''}</td>
                    <td className="small">{g.deletions.count}{g.deletions.recent[0] ? ` · last ${day(g.deletions.recent[0].at)}${g.deletions.recent[0].record ? ` (${g.deletions.recent[0].record})` : ''}` : ''}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          {showGov && <p className="muted small">Exports come from the company export log; deletions from the change log. {gov.disposals_logged} retention disposals recorded. <Link href="/dashboard/governance/retention">Set retention rules</Link></p>}
        </div>
      )}
    </section>
  );
}
