import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';

// Win chances (migration 8231): every open deal scored 0-100 from plain rules, with the reasons shown.

type Why = { points: number; reason: string };
type Band = 'likely' | 'possible' | 'at_risk';
type Deal = { id: string; title: string; company_id: string | null; company: string | null; stage: string;
  value: number | null; expected_close: string | null; score: number; band: Band; why: Why[] };
type Report = { totals: { open: number; likely: number; possible: number; at_risk: number; value: number; weighted: number }; deals: Deal[] };

const BAND_LABEL: Record<Band, string> = { likely: 'Likely', possible: 'Possible', at_risk: 'At risk' };
const BAND_BADGE: Record<Band, string> = { likely: 'success', possible: 'pending', at_risk: 'failed' };

export default function DealScores() {
  return <AppShell><DealScoresApp /></AppShell>;
}

function DealScoresApp() {
  const [r, setR] = useState<Report | null>(null);
  const [error, setError] = useState('');
  const [band, setBand] = useState<Band | ''>('');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    setR(null);
    try { setR(await rpc<Report>('crm', 'g8231_deal_scores', { p_limit: 300 })); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Win chances</h1>
      <p className="muted">Each open deal gets a score out of 100 for how likely it is to be won. The score comes from simple rules
        (stage, recent work, next steps, close date, past wins with the company), and you can see every reason.</p>
    </div></div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Win chances didn’t load" message={error} onRetry={load} /></div>;
  if (!r) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={6} columns={5} /></div>;

  const t = r.totals;
  const deals = band ? r.deals.filter((d) => d.band === band) : r.deals;
  return (
    <div className="stack">
      <CrmNav />
      {head}
      <section className="stats">
        <div className="card"><div className="muted small">Open deals</div><strong>{t.open}</strong></div>
        <div className="card"><div className="muted small">Likely (70+)</div><strong>{t.likely}</strong></div>
        <div className="card"><div className="muted small">At risk (under 40)</div><strong className={t.at_risk > 0 ? 'text-danger' : ''}>{t.at_risk}</strong></div>
        <div className="card"><div className="muted small">Open value, weighted by score</div><strong>{money(t.weighted)}</strong>
          <div className="muted small">of {money(t.value)} in total</div></div>
      </section>
      <label>Show{' '}
        <select value={band} onChange={(e) => setBand(e.target.value as Band | '')}>
          <option value="">All open deals</option>
          {(Object.keys(BAND_LABEL) as Band[]).map((b) => <option key={b} value={b}>{BAND_LABEL[b]}</option>)}
        </select>
      </label>
      {deals.length === 0 ? (
        <EmptyState title="No open deals here" line="When you have open deals in your pipeline, each one gets a score on this page." />
      ) : (
        <div className="table-wrap"><table>
          <thead><tr><th className="num">Score</th><th>Deal</th><th>Company</th><th>Stage</th><th>Close date</th><th className="num">Value</th><th /></tr></thead>
          <tbody>{deals.map((d) => (
            <DealRow key={d.id} d={d} open={open === d.id} onToggle={() => setOpen(open === d.id ? null : d.id)} />
          ))}</tbody>
        </table></div>
      )}
      <p className="muted small">Scores are a guide, not a promise. They update each time you open this page and never change a deal.</p>
    </div>
  );
}

function DealRow({ d, open, onToggle }: { d: Deal; open: boolean; onToggle: () => void }) {
  return (
    <>
      <tr>
        <td className="num"><strong>{d.score}</strong> <span className={`badge ${BAND_BADGE[d.band]}`}>{BAND_LABEL[d.band]}</span></td>
        <td><Link href={`/dashboard/crm/deal/${d.id}`}>{d.title || 'Untitled deal'}</Link></td>
        <td>{d.company_id ? <Link href={`/dashboard/crm/company/${d.company_id}`}>{d.company}</Link> : <span className="muted">—</span>}</td>
        <td>{d.stage}</td>
        <td>{d.expected_close ? formatDate(d.expected_close) : <span className="muted">Not set</span>}</td>
        <td className="num">{d.value === null ? '—' : money(d.value)}</td>
        <td><button className="secondary small" onClick={onToggle} aria-expanded={open}>{open ? 'Hide' : 'Why?'}</button></td>
      </tr>
      {open && (
        <tr><td colSpan={7}>
          <ul className="small" style={{ margin: 0 }}>
            {d.why.map((w, i) => (
              <li key={i}><strong className={w.points < 0 ? 'text-danger' : ''}>{w.points > 0 ? `+${w.points}` : w.points}</strong> {w.reason}</li>
            ))}
          </ul>
        </td></tr>
      )}
    </>
  );
}
