import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ProjectsNav from '@/components/ProjectsNav';
import PortfolioItemForm, { PfItem, PfOption } from '@/components/PortfolioItemForm';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function Portfolio() {
  return <AppShell><PortfolioApp /></AppShell>;
}

type Why = { label: string; rating: number; weight: number; points: number };
type Item = PfItem & {
  bucket_name: string | null; gate_name: string | null; project_name: string | null;
  score: number; risk_level: 'high' | 'medium' | 'low'; why: Why[]; risk_reasons: string[];
};
type Bucket = { id: string; name: string; target_pct: number; actual_pct: number; cost: number; items: number };
type Month = { month: string; capacity: number; demand: number; over: boolean };
type Gate = { id: string; position: number; name: string; checklist: string | null; items: number };
type Data = {
  currency: string; is_manager: boolean; items: Item[]; buckets: Bucket[]; months: Month[]; gates: Gate[];
  totals: { items: number; proposed: number; active: number; active_cost: number; high_risk: number; high_risk_cost: number; avg_score: number | null; over_months: number };
};

const STATUS: Record<string, string> = { proposed: 'Proposed', approved: 'Approved', running: 'Running', paused: 'On hold', done: 'Done', dropped: 'Stopped' };
const RISK: Record<string, string> = { high: 'High', medium: 'Medium', low: 'Low' };
const monthLabel = (v: string) => new Date(`${v}T00:00:00`).toLocaleDateString(undefined, { month: 'short', year: '2-digit' });
const hrs = (n: number) => `${Math.round(n).toLocaleString()}h`;

function PortfolioApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [show, setShow] = useState<'open' | 'proposed' | 'active' | 'risk' | 'all'>('open');
  const [why, setWhy] = useState<Item | null>(null);
  const [edit, setEdit] = useState<Partial<PfItem> | null>(null);
  const [gate, setGate] = useState<Item | null>(null);

  const load = useCallback(() => {
    rpc<Data>('projects', 'pf_overview').then((d) => { setData(d); setError(''); }).catch((e) => setError(e.message));
  }, []);
  useEffect(() => { load(); }, [load]);

  const items = (data?.items || []).filter((i) =>
    show === 'all' ? true
      : show === 'open' ? !['done', 'dropped'].includes(i.status)
      : show === 'proposed' ? i.status === 'proposed'
      : show === 'active' ? ['approved', 'running'].includes(i.status)
      : i.risk_level === 'high' && !['done', 'dropped'].includes(i.status));
  const options: PfOption = { buckets: data?.buckets || [], gates: data?.gates || [] };
  const peak = Math.max(1, ...(data?.months || []).map((m) => Math.max(m.capacity, m.demand)));
  const cur = (n: number) => money(n, data?.currency);

  return (
    <div className="stack">
      <ProjectsNav />
      <div className="page-head">
        <div>
          <h1>Portfolio</h1>
          <p className="muted">Every proposal and project ranked by a score you can explain, with spend by bucket, team hours against what the plan needs, and what is risky.</p>
        </div>
        <div className="row-actions">
          <Link href="/dashboard/projects/portfolio-setup" className="button ghost">Set up scoring and stages</Link>
          {data?.is_manager && <button type="button" onClick={() => setEdit({})}>Add to portfolio</button>}
        </div>
      </div>
      <ErrorNotice message={error} onRetry={load} />

      {!data ? (error ? null : <SkeletonStats />) : (
        <div className="stats">
          <div className="card"><div className="stat-label">In the portfolio</div><div className="stat-value">{data.totals.items}</div><div className="muted">{data.totals.proposed} waiting for a decision</div></div>
          <div className="card"><div className="stat-label">Approved or running</div><div className="stat-value">{data.totals.active}</div><div className="muted">{cur(data.totals.active_cost)} committed</div></div>
          <div className="card"><div className="stat-label">Average score</div><div className="stat-value">{data.totals.avg_score ?? '–'}</div><div className="muted">Out of 100</div></div>
          <div className="card"><div className="stat-label">High risk</div><div className="stat-value">{data.totals.high_risk}</div><div className="muted">{cur(data.totals.high_risk_cost)} of spend at risk</div></div>
          <div className="card"><div className="stat-label">Months over capacity</div><div className="stat-value">{data.totals.over_months}</div><div className="muted">In the next 12</div></div>
        </div>
      )}

      {data && data.items.length === 0 ? (
        <div className="card">
          <EmptyState icon="inbox" title="Nothing in the portfolio yet"
            line="Add the projects and ideas you are weighing up. Each one gets a score out of 100 so you can see what to do first."
            action={data.is_manager ? { label: 'Add to portfolio', onClick: () => setEdit({}) } : undefined} />
        </div>
      ) : data && (
        <>
          <div className="card table-wrap">
            <h2>Ranked by score</h2>
            <Segmented label="Show" value={show} onChange={setShow} options={[
              { value: 'open', label: 'Open' }, { value: 'proposed', label: 'Proposed' }, { value: 'active', label: 'Approved or running' },
              { value: 'risk', label: 'High risk' }, { value: 'all', label: 'All' }]} />
            {items.length === 0 ? <EmptyState compact icon="search" title="Nothing matches" action={{ label: 'Show all', onClick: () => setShow('all') }} /> : (
              <table>
                <thead><tr><th scope="col">#</th><th scope="col">Name</th><th scope="col" className="num">Score</th><th scope="col">Stage</th><th scope="col">Bucket</th><th scope="col">Status</th><th scope="col">Risk</th><th scope="col" className="num">Cost</th><th scope="col" className="num">Hours</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {items.map((i, n) => (
                    <tr key={i.id}>
                      <td className="muted">{n + 1}</td>
                      <td className="wrap"><strong>{i.title}</strong>{i.project_id && <div className="small"><Link href={`/dashboard/projects/${i.project_id}`}>{i.project_name || 'Linked project'}</Link></div>}</td>
                      <td className="num"><button type="button" className="link" onClick={() => setWhy(i)} aria-label={`Why ${i.title} scores ${i.score}`}>{i.score} · Why?</button></td>
                      <td>{i.gate_name || <span className="muted">–</span>}</td>
                      <td>{i.bucket_name || <span className="muted">–</span>}</td>
                      <td>{STATUS[i.status]}</td>
                      <td><span className={`badge ${i.risk_level === 'high' ? 'danger' : i.risk_level === 'medium' ? 'warning' : ''}`} title={i.risk_reasons.join('. ')}>{RISK[i.risk_level]}</span></td>
                      <td className="num">{cur(i.cost)}</td>
                      <td className="num">{hrs(i.hours_needed)}</td>
                      <td className="row-actions">
                        {data.is_manager && !['done', 'dropped'].includes(i.status) && data.gates.length > 0 && <button type="button" className="small" onClick={() => setGate(i)}>Stage decision</button>}
                        {data.is_manager && <button type="button" className="small ghost" onClick={() => setEdit(i)}>Edit</button>}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>

          <div className="card table-wrap">
            <h2>Team hours: what we have against what the plan needs</h2>
            <p className="muted small">Approved and running items only. Each item&apos;s hours are spread evenly over its months. Capacity is {hrs(data.months[0]?.capacity || 0)} a month (change it in set-up).</p>
            <table>
              <thead><tr><th scope="col">Month</th><th scope="col" className="num">Needed</th><th scope="col" className="num">Available</th><th scope="col">Load</th></tr></thead>
              <tbody>
                {data.months.map((m) => (
                  <tr key={m.month}>
                    <td>{monthLabel(m.month)}</td>
                    <td className="num">{hrs(m.demand)}</td>
                    <td className="num">{hrs(m.capacity)}</td>
                    <td style={{ minWidth: 160 }}>
                      <div aria-hidden style={{ background: 'var(--surface-2, #eee)', borderRadius: 4, height: 8 }}>
                        <div style={{ width: `${Math.min(100, (100 * m.demand) / peak)}%`, height: 8, borderRadius: 4, background: m.over ? 'var(--danger, #c0392b)' : 'var(--accent, #2f6fed)' }} />
                      </div>
                      <span className="small">{m.over ? `Over by ${hrs(m.demand - m.capacity)}` : m.capacity > 0 ? `${Math.round((100 * m.demand) / m.capacity)}% booked` : 'No capacity set'}</span>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          <div className="card table-wrap">
            <h2>Spend by bucket</h2>
            {data.buckets.length === 0 ? <EmptyState compact icon="inbox" title="No buckets yet" line="Buckets show if spend matches what you planned, for example grow, run and fix." /> : (
              <table>
                <thead><tr><th scope="col">Bucket</th><th scope="col" className="num">Items</th><th scope="col" className="num">Spend</th><th scope="col" className="num">Actual share</th><th scope="col" className="num">Target</th><th scope="col">Verdict</th></tr></thead>
                <tbody>
                  {data.buckets.map((b) => {
                    const gap = b.actual_pct - b.target_pct;
                    return (
                      <tr key={b.id}>
                        <td>{b.name}</td><td className="num">{b.items}</td><td className="num">{cur(b.cost)}</td>
                        <td className="num">{b.actual_pct}%</td><td className="num">{b.target_pct}%</td>
                        <td>{Math.abs(gap) <= 5 ? 'On target' : gap > 0 ? `${Math.round(gap)} points over` : `${Math.round(-gap)} points under`}</td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      {why && (
        <Modal title={`Why ${why.title} scores ${why.score}`} onClose={() => setWhy(null)}>
          <p className="muted">Each rating (1 to 5) is multiplied by its weight. Risk and effort count the other way: low risk and low effort score higher.</p>
          <table>
            <thead><tr><th>What</th><th className="num">Rating</th><th className="num">Weight</th><th className="num">Points</th></tr></thead>
            <tbody>{why.why.map((w) => <tr key={w.label}><td>{w.label}</td><td className="num">{w.rating} / 5</td><td className="num">{w.weight}</td><td className="num">{w.points}</td></tr>)}</tbody>
          </table>
          <h3>Risk: {RISK[why.risk_level]}</h3>
          {why.risk_reasons.length ? <ul>{why.risk_reasons.map((r) => <li key={r}>{r}</li>)}</ul> : <p className="muted">Nothing raises the risk.</p>}
          <div className="form-actions"><button type="button" onClick={() => setWhy(null)}>Close</button></div>
        </Modal>
      )}
      {edit && <PortfolioItemForm item={edit} options={options} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); load(); }} />}
      {gate && <GateDecision item={gate} gates={data?.gates || []} onClose={() => setGate(null)} onSaved={() => { setGate(null); load(); }} />}
    </div>
  );
}

type Hist = { gate: string | null; decision: string; note: string | null; at: string };

function GateDecision({ item, gates, onClose, onSaved }: { item: Item; gates: Gate[]; onClose: () => void; onSaved: () => void }) {
  const [note, setNote] = useState('');
  const [hist, setHist] = useState<Hist[] | null>(null);
  const { busy, run } = useSubmit();
  const current = gates.find((g) => g.id === item.gate_id);
  useEffect(() => { rpc<Hist[]>('projects', 'pf_gate_history', { p_item: item.id }).then(setHist).catch(() => setHist([])); }, [item.id]);

  const decide = (decision: 'go' | 'hold' | 'stop') => run(async () => {
    try {
      await rpc('projects', 'pf_gate_decide', { p_item: item.id, p_decision: decision, p_note: note });
      toast.success(decision === 'go' ? 'Moved on' : decision === 'hold' ? 'Put on hold' : 'Stopped');
      onSaved();
    } catch (e) { toast.error((e as Error).message); }
  });

  return (
    <Modal title={`Stage decision: ${item.title}`} onClose={onClose}>
      <p>Now at <strong>{current?.name || 'no stage'}</strong>.</p>
      {current?.checklist && <p className="muted">Before moving on: {current.checklist}</p>}
      <label>Note (optional)<textarea value={note} maxLength={2000} onChange={(e) => setNote(e.target.value)} /></label>
      <div className="form-actions">
        <button type="button" disabled={busy} onClick={() => decide('go')}>Go to next stage</button>
        <button type="button" className="ghost" disabled={busy} onClick={() => decide('hold')}>Put on hold</button>
        <button type="button" className="danger" disabled={busy} onClick={() => decide('stop')}>Stop it</button>
      </div>
      <h3>Past decisions</h3>
      {!hist ? <SkeletonTable rows={2} columns={3} /> : hist.length === 0 ? <p className="muted">None yet.</p> : (
        <ul>{hist.map((h) => <li key={h.at}>{formatDate(h.at)}: {h.decision === 'go' ? 'Go' : h.decision === 'hold' ? 'Hold' : 'Stop'} at {h.gate || 'no stage'}{h.note ? `. ${h.note}` : ''}</li>)}</ul>
      )}
    </Modal>
  );
}
