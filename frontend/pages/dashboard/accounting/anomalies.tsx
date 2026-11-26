import { useCallback, useEffect, useMemo, useState } from 'react';
import Link from 'next/link';
import AccountingNav from '@/components/AccountingNav';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import k from '@/styles/accounting.module.css';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc, rpcMaybe } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Anomalies() {
  return <AppShell><Detector /></AppShell>;
}

type LinkRef = { type: string; id: string; label: string | null };
type Finding = {
  id: string; finding_key: string; detector: string; severity: 'low' | 'medium' | 'high'; score: number;
  title: string; reason: string; record_type: string | null; record_id: string | null; record_date: string | null;
  amount: number | null; links: LinkRef[]; status: 'new' | 'reviewing' | 'dismissed' | 'confirmed';
  note: string | null; reviewed_at: string | null; first_seen_at: string; last_seen_at: string;
};
type Benford = {
  n: number; mad: number | null; chi_square: number | null; chi_square_passes: boolean; verdict: string;
  digits: { digit: number; observed: number; observed_pct: number; expected_pct: number }[];
};
type Entity = { kind: string; id: string; name: string; n: number; mad: number; chi_square: number; verdict: string };
type Overview = {
  last_run: { id: string; from: string; to: string; found: number; new: number; at: string } | null;
  benford: { overall: Benford | null; entities: Entity[] } | null;
  by_detector: Record<string, { open: number; total: number; high: number }>;
  by_severity: Record<string, number>;
  by_status: Record<string, number>;
  findings: Finding[];
};

const DETECTORS: { key: string; label: string; hint: string }[] = [
  { key: 'duplicate', label: 'Duplicates', hint: 'Bills and payments that look entered or paid twice' },
  { key: 'manual_journal', label: 'Manual journals', hint: 'Weekend, late-night, round, rare or after-close entries' },
  { key: 'outlier', label: 'Outliers', hint: 'Amounts far above the usual for that account or vendor' },
  { key: 'benford', label: "Benford's law", hint: 'First-digit patterns that look made up' },
  { key: 'vendor_risk', label: 'Vendor risks', hint: 'Shared bank details, new vendors paid fast, bank changes' },
  { key: 'sequence', label: 'Number gaps', hint: 'Missing or repeated invoice and bill numbers' }
];
const LABEL: Record<string, string> = Object.fromEntries(DETECTORS.map((d) => [d.key, d.label]));
const STATUS_LABEL: Record<string, string> = { new: 'New', reviewing: 'Reviewing', dismissed: 'Dismissed', confirmed: 'Confirmed issue' };
const VERDICT: Record<string, string> = {
  close: 'Close conformity', acceptable: 'Acceptable conformity', marginal: 'Marginal conformity',
  nonconformity: 'Nonconformity', too_few: 'Too few amounts to judge (need 50+)'
};
const SEV_COLOR: Record<string, string> = { high: 'var(--bad)', medium: 'var(--warn)', low: 'var(--muted)' };

function hrefFor(l: LinkRef): string | null {
  switch (l.type) {
    case 'bill': return '/dashboard/accounting/bills';
    case 'payment': return '/dashboard/accounting/bills';
    case 'journal': return '/dashboard/accounting/journal';
    case 'vendor': return '/dashboard/accounting/vendors';
    case 'account': return '/dashboard/accounting/ledger';
    case 'invoice': return `/dashboard/accounting/invoice/${l.id}`;
    case 'employee': return `/dashboard/hr/employee/${l.id}`;
    default: return null;
  }
}

function daysAgo(n: number) {
  const d = new Date();
  d.setDate(d.getDate() - n);
  return d.toISOString().slice(0, 10);
}

function benfordSummary(data: Benford) {
  if (!data.digits.length) return 'No amounts to compare.';
  const worst = data.digits.reduce((a, d) => Math.abs(Number(d.observed_pct) - Number(d.expected_pct)) > Math.abs(Number(a.observed_pct) - Number(a.expected_pct)) ? d : a);
  return `${data.n} amounts. Biggest gap at digit ${worst.digit}: ${(Number(worst.observed_pct) * 100).toFixed(1)}% actual against ${(Number(worst.expected_pct) * 100).toFixed(1)}% expected.`;
}

function BenfordChart({ data }: { data: Benford }) {
  const w = 460, h = 200, pad = 28;
  const max = Math.max(0.35, ...data.digits.map((d) => Math.max(Number(d.observed_pct), Number(d.expected_pct))));
  const slot = (w - pad * 2) / 9;
  const y = (v: number) => h - pad - (v / max) * (h - pad * 2);
  const expectedPath = data.digits.map((d, i) => `${i === 0 ? 'M' : 'L'}${pad + slot * i + slot / 2},${y(Number(d.expected_pct))}`).join(' ');
  return (
    <svg viewBox={`0 0 ${w} ${h}`} style={{ width: '100%', maxWidth: 560, height: 'auto' }} role="img" aria-label={`First-digit distribution compared with Benford's law. ${benfordSummary(data)}`}>
      <line x1={pad} y1={h - pad} x2={w - pad} y2={h - pad} stroke="currentColor" strokeOpacity={0.3} />
      {data.digits.map((d, i) => {
        const x = pad + slot * i + slot * 0.2;
        const top = y(Number(d.observed_pct));
        return (
          <g key={d.digit}>
            <rect x={x} y={top} width={slot * 0.6} height={h - pad - top} fill="var(--accent)" opacity={0.8}>
              <title>{`Digit ${d.digit}: ${(Number(d.observed_pct) * 100).toFixed(1)}% actual (${d.observed}), ${(Number(d.expected_pct) * 100).toFixed(1)}% expected`}</title>
            </rect>
            <text x={pad + slot * i + slot / 2} y={h - pad + 14} textAnchor="middle" fontSize={11} fill="currentColor">{d.digit}</text>
          </g>
        );
      })}
      <path d={expectedPath} fill="none" stroke="var(--warn)" strokeWidth={2} />
      {data.digits.map((d, i) => <circle key={d.digit} cx={pad + slot * i + slot / 2} cy={y(Number(d.expected_pct))} r={3} fill="var(--warn)" />)}
      <text x={pad} y={14} fontSize={11} fill="currentColor" opacity={0.7}>Bars: your amounts. Line: Benford's expected share.</text>
      <desc>{benfordSummary(data)}</desc>
    </svg>
  );
}

function Detector() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [from, setFrom] = useState(daysAgo(90));
  const [to, setTo] = useState(today());
  const [detector, setDetector] = useState('');
  const [severity, setSeverity] = useState('');
  const [status, setStatus] = useState('open');
  const [search, setSearch] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [note, setNote] = useState('');
  const [chartKey, setChartKey] = useState('overall');
  const [chart, setChart] = useState<Benford | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Overview>('accounting', 'anomaly_overview', {});
      setData(d);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  useEffect(() => {
    if (!data) return;
    if (chartKey === 'overall') { setChart(data.benford?.overall || null); return; }
    const [kind, id] = chartKey.split(':');
    rpcMaybe<Benford>('accounting', 'anomaly_benford', { p_from: data.last_run?.from || null, p_to: data.last_run?.to || null, p_kind: kind, p_id: id })
      .then(setChart).catch((err) => setError(err.message));
  }, [chartKey, data]);

  const scan = () => run(async () => {
    try {
      const r = await rpc<{ found: number; new: number }>('accounting', 'run_anomaly_scan', { p_from: from, p_to: to });
      toast.success(r.new > 0 ? `Scan done: ${r.new} new finding${r.new === 1 ? '' : 's'}` : `Scan done: nothing new (${r.found} still flagged)`);
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const review = (f: Finding, next: Finding['status']) => run(async () => {
    try {
      await rpc('accounting', 'review_anomaly', { p_finding: f.id, p_status: next, p_note: note || null });
      toast.success(next === 'dismissed' ? 'Dismissed. Future scans will keep it dismissed.' : `Marked as ${STATUS_LABEL[next].toLowerCase()}`);
      setOpen(null);
      setNote('');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const rows = useMemo(() => (data?.findings || []).filter((f) =>
    (!detector || f.detector === detector) &&
    (!severity || f.severity === severity) &&
    (status === 'all' || (status === 'open' ? (f.status === 'new' || f.status === 'reviewing') : f.status === status)) &&
    (!search || (f.title + ' ' + f.reason).toLowerCase().includes(search.toLowerCase()))
  ), [data, detector, severity, status, search]);

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice message={error} onRetry={load} /> : <SkeletonTable rows={8} columns={5} />}</div>;
  }

  const openTotal = (data.by_severity.high || 0) + (data.by_severity.medium || 0) + (data.by_severity.low || 0);
  const highOpen = data.by_severity.high || 0;
  const newCount = data.by_status.new || 0;
  const stale = !data.last_run || (Date.now() - new Date(data.last_run.at).getTime()) > 30 * 86400000;
  const clearFilters = () => { setDetector(''); setSeverity(''); setStatus('open'); setSearch(''); };

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Anomaly detection</h1>
          <p className="muted">
            Rule-based checks for duplicate bills and payments, unusual manual journals, outliers, Benford's law, vendor bank risks and
            numbering gaps. Every finding explains why it was flagged.
            {data.last_run ? ` Last scan ${formatDate(data.last_run.at)} covered ${formatDate(data.last_run.from)} to ${formatDate(data.last_run.to)}.` : ' No scan has been run yet.'}
          </p>
        </div>
        <div className="actions">
          <label>From <input type="date" value={from} max={to} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To <input type="date" value={to} min={from} onChange={(e) => setTo(e.target.value)} /></label>
          <button type="button" onClick={scan} disabled={busy}>{busy ? 'Scanning...' : 'Run scan'}</button>
        </div>
      </div>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {(highOpen > 0 || newCount > 0 || stale) && (
        <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {highOpen > 0 && <li>{highOpen} high-risk finding{highOpen === 1 ? '' : 's'} open <button type="button" className="small ghost" onClick={() => { clearFilters(); setSeverity('high'); }}>Show them</button></li>}
            {newCount > 0 && <li>{newCount} new finding{newCount === 1 ? '' : 's'} nobody has started reviewing <button type="button" className="small ghost" onClick={() => { clearFilters(); setStatus('new'); }}>Show them</button></li>}
            {stale && <li>{data.last_run ? `Last scan was ${formatDate(data.last_run.at)}, over 30 days ago` : 'No scan has been run yet'}. Run a scan to check recent activity.</li>}
          </ul>
        </div>
      )}

      <div className="stats">
        <div className="card"><div className="stat-label">Open findings</div><div className="stat-value">{openTotal}</div></div>
        <div className="card"><div className="stat-label">High risk</div><div className="stat-value" style={{ color: SEV_COLOR.high }}>{data.by_severity.high || 0}</div></div>
        <div className="card"><div className="stat-label">Medium risk</div><div className="stat-value" style={{ color: SEV_COLOR.medium }}>{data.by_severity.medium || 0}</div></div>
        <div className="card"><div className="stat-label">Confirmed issues</div><div className="stat-value">{data.by_status.confirmed || 0}</div></div>
        <div className="card"><div className="stat-label">Dismissed</div><div className="stat-value">{data.by_status.dismissed || 0}</div></div>
      </div>

      <div className="stats">
        {DETECTORS.map((d) => {
          const c = data.by_detector[d.key] || { open: 0, total: 0, high: 0 };
          return (
            <button key={d.key} type="button" className="card" style={{ textAlign: 'left', cursor: 'pointer', outline: detector === d.key ? '2px solid var(--accent)' : undefined }}
              onClick={() => setDetector(detector === d.key ? '' : d.key)} title={d.hint} aria-pressed={detector === d.key}>
              <div className="stat-label">{d.label}</div>
              <div className="stat-value">{c.open}</div>
              <div className="muted" style={{ fontSize: 12 }}>{c.high > 0 ? `${c.high} high risk, ` : ''}{c.total} found in total</div>
            </button>
          );
        })}
      </div>

      <div className="card table-wrap" aria-live="polite">
        <h2>Findings</h2>
        <div className="actions" style={{ flexWrap: 'wrap', marginBottom: 12 }}>
          <select value={detector} onChange={(e) => setDetector(e.target.value)} aria-label="Check">
            <option value="">All checks</option>
            {DETECTORS.map((d) => <option key={d.key} value={d.key}>{d.label}</option>)}
          </select>
          <select value={severity} onChange={(e) => setSeverity(e.target.value)} aria-label="Risk">
            <option value="">Any risk</option>
            <option value="high">High</option>
            <option value="medium">Medium</option>
            <option value="low">Low</option>
          </select>
          <select value={status} onChange={(e) => setStatus(e.target.value)} aria-label="Status">
            <option value="open">Open (new and reviewing)</option>
            <option value="new">New</option>
            <option value="reviewing">Reviewing</option>
            <option value="confirmed">Confirmed issues</option>
            <option value="dismissed">Dismissed</option>
            <option value="all">All</option>
          </select>
          <label className={k.search}><span className="sr-only">Search findings</span><input type="search" placeholder="Search reasons" value={search} onChange={(e) => setSearch(e.target.value)} /></label>
        </div>
        {rows.length === 0 ? (
          data.findings.length === 0
            ? <EmptyState icon="search" title="Nothing flagged yet" line="Choose a date range and run a scan." />
            : <EmptyState icon="search" title="No findings match these filters" line="Try another check, risk or status." action={{ label: 'Clear filters', onClick: clearFilters }} />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Risk</th><th>Finding</th><th className={k.lo}>Check</th><th className={k.lo}>Date</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
            <tbody>
              {rows.map((f) => (
                <FindingRow key={f.id} f={f} expanded={open === f.id} busy={busy} note={note} setNote={setNote}
                  onToggle={() => { setOpen(open === f.id ? null : f.id); setNote(f.note || ''); }} onReview={review} />
              ))}
            </tbody>
          </table>
        )}
      </div>

      <div className="card">
        <h2>Benford's law: first digits</h2>
        <p className="muted">
          In natural financial data about 30% of amounts start with 1 and under 5% start with 9. Large deviations can point to
          invented, rounded or split amounts. Mean absolute deviation (MAD) under 0.006 is close, under 0.012 acceptable,
          under 0.015 marginal, above that nonconformity.
        </p>
        <div className="actions" style={{ marginBottom: 8 }}>
          <select value={chartKey} onChange={(e) => setChartKey(e.target.value)} aria-label="Benford scope">
            <option value="overall">All journal lines in the last scan</option>
            {(data.benford?.entities || []).map((e) => <option key={e.kind + e.id} value={`${e.kind}:${e.id}`}>{e.kind === 'vendor' ? 'Vendor' : 'Account'}: {e.name}</option>)}
          </select>
        </div>
        {chart && Number(chart.n) > 0 ? (
          <>
            <BenfordChart data={chart} />
            <p>
              <strong>{VERDICT[chart.verdict] || chart.verdict}</strong> &middot; {chart.n} amounts &middot; MAD {chart.mad ?? '-'} &middot;
              chi-square {chart.chi_square ?? '-'} ({chart.chi_square_passes ? 'within' : 'above'} the 15.51 limit at 5%)
            </p>
          </>
        ) : <p className="muted">Run a scan to see the first-digit pattern.</p>}
        {(data.benford?.entities || []).length > 0 && (
          <table>
            <thead><tr><th>Account or vendor</th><th className="num">Amounts</th><th className="num">MAD</th><th className="num">Chi-square</th><th>Verdict</th></tr></thead>
            <tbody>
              {(data.benford?.entities || []).map((e) => (
                <tr key={e.kind + e.id}><td>{e.kind === 'vendor' ? 'Vendor' : 'Account'}: {e.name}</td><td className="num">{e.n}</td>
                  <td className="num">{e.mad}</td><td className="num">{e.chi_square}</td><td>{VERDICT[e.verdict] || e.verdict}</td></tr>
              ))}
            </tbody>
          </table>
        )}
      </div>
    </div>
  );
}

function FindingRow({ f, expanded, busy, note, setNote, onToggle, onReview }: {
  f: Finding; expanded: boolean; busy: boolean; note: string; setNote: (v: string) => void;
  onToggle: () => void; onReview: (f: Finding, s: Finding['status']) => void;
}) {
  return (
    <>
      <tr>
        <td><span style={{ color: SEV_COLOR[f.severity], fontWeight: 600 }}>{f.severity === 'high' ? 'High' : f.severity === 'medium' ? 'Medium' : 'Low'}</span> <span className="muted">{f.score}</span></td>
        <td><strong>{f.title}</strong><div className="muted" style={{ fontSize: 13 }}>{f.reason}</div></td>
        <td className={k.lo}>{LABEL[f.detector] || f.detector}</td>
        <td className={k.lo}>{f.record_date ? formatDate(f.record_date) : '-'}</td>
        <td className="num">{f.amount != null ? money(f.amount) : '-'}</td>
        <td>{STATUS_LABEL[f.status]}</td>
        <td><button type="button" className="ghost small" onClick={onToggle} aria-expanded={expanded}>{expanded ? 'Close' : 'Review'}</button></td>
      </tr>
      {expanded && (
        <tr>
          <td colSpan={7}>
            <div className="stack" style={{ gap: 8 }}>
              {f.links.length > 0 && (
                <div>
                  <span className="muted">Records: </span>
                  {f.links.map((l, i) => {
                    const href = hrefFor(l);
                    const label = l.label || l.type;
                    return <span key={l.type + l.id + i}>{i > 0 && ', '}{href ? <Link href={href}>{label}</Link> : label}</span>;
                  })}
                </div>
              )}
              <div className="muted" style={{ fontSize: 12 }}>
                First flagged {formatDate(f.first_seen_at)}, last seen {formatDate(f.last_seen_at)}
                {f.reviewed_at ? `, reviewed ${formatDate(f.reviewed_at)}` : ''}.
              </div>
              <label>Note
                <textarea rows={2} maxLength={2000} value={note} onChange={(e) => setNote(e.target.value)}
                  placeholder="What did you check? A note is needed to dismiss or confirm." />
              </label>
              <div className="actions">
                {f.status !== 'reviewing' && <button type="button" className="ghost" disabled={busy} onClick={() => onReview(f, 'reviewing')}>Start review</button>}
                <button type="button" disabled={busy} onClick={() => onReview(f, 'confirmed')}>Confirm issue</button>
                <button type="button" className="ghost" disabled={busy} onClick={() => onReview(f, 'dismissed')}>Dismiss</button>
                {f.status !== 'new' && <button type="button" className="ghost" disabled={busy} onClick={() => onReview(f, 'new')}>Reopen</button>}
              </div>
            </div>
          </td>
        </tr>
      )}
    </>
  );
}
