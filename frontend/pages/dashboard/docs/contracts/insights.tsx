import Link from 'next/link';
import { Fragment, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { CONTRACT_STATUS, KIND_LABEL, cur, day, errorText, inDays, pill } from '@/lib/revenue';
import { contractLabel } from './index';

export default function ContractInsights() {
  return <AppShell><InsightsApp /></AppShell>;
}

type Reason = { points: number; why: string };
type Insights = {
  base_currency: string;
  by_status: { status: string; count: number; value: number }[];
  by_kind: { kind: string; count: number; value: number }[];
  totals: { active: number; active_value: number; ending_90: number; ending_90_value: number; auto_renew: number; avg_days_to_sign: number | null };
  risk: { id: string; number: number; title: string; counterparty: string; status: string; value: number | null; currency: string | null; score: number; band: 'high' | 'medium' | 'low'; reasons: Reason[] }[];
  signatures: { id: string; number: number; title: string; counterparty: string; request_status: string | null; sent_at: string | null; days_waiting: number | null; signed: number; signers: number; waiting_on: string | null }[];
  obligations: { id: string; contract_id: string; number: number; counterparty: string; title: string; party: 'us' | 'them'; due_date: string; overdue: boolean; owner: string | null }[];
};
type Tab = 'risk' | 'signatures' | 'obligations' | 'numbers';
const BAND: Record<string, [string, string]> = { high: ['overdue', 'High'], medium: ['pending', 'Medium'], low: ['active', 'Low'] };

function InsightsApp() {
  const [data, setData] = useState<Insights | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('risk');
  const [open, setOpen] = useState<string | null>(null);

  const load = useCallback(async () => {
    try { setData(await rpc<Insights>('revenue', 'ci8271_insights')); setError(''); } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const money = (v: number | null | undefined, c?: string | null) => (v === null || v === undefined ? '-' : cur(v, c || data?.base_currency || 'USD'));

  return (
    <div className="stack">
      <DocsNav />
      <div className="page-head">
        <div>
          <h1>Contract insights</h1>
          <p className="muted">Which contracts need a look, who still has to sign, what is due soon, and the numbers across all your contracts.</p>
        </div>
      </div>

      {error && !data ? <ErrorNotice title="Insights didn’t load" message={error} onRetry={load} />
        : !data ? <div aria-busy="true"><SkeletonStats /><SkeletonTable rows={6} columns={5} /></div>
        : (
          <>
            <div className="stats">
              <Stat label="Active contracts" value={data.totals.active} note={money(data.totals.active_value)} />
              <Stat label="Ending in 90 days" value={data.totals.ending_90} note={money(data.totals.ending_90_value)} tone={data.totals.ending_90 ? 'warn' : undefined} />
              <Stat label="High risk" value={data.risk.filter((x) => x.band === 'high').length} tone={data.risk.some((x) => x.band === 'high') ? 'bad' : 'good'} />
              <Stat label="Waiting for signatures" value={data.signatures.length} />
              <Stat label="Average days to sign" value={data.totals.avg_days_to_sign ?? '-'} note="Last 12 months" />
            </div>

            <Segmented<Tab> label="Show" value={tab} onChange={setTab} options={[
              { value: 'risk', label: `Risk ${data.risk.filter((x) => x.score > 0).length}` },
              { value: 'signatures', label: `Signatures ${data.signatures.length}` },
              { value: 'obligations', label: `Due in 30 days ${data.obligations.length}` },
              { value: 'numbers', label: 'Numbers' }]} />

            {tab === 'risk' && (data.risk.length === 0
              ? <div className="card"><EmptyState compact icon="check" tone="done" title="No open contracts" line="Contracts that are drafts, in review, out for signature or active are scored here." action={{ label: 'Go to contracts', href: '/dashboard/docs/contracts' }} /></div>
              : (
                <div className="card table-wrap">
                  <p className="muted small">Each contract gets points for things that tend to cause trouble. 50 or more is high, 25 to 49 medium. Open a row to see why.</p>
                  <table>
                    <caption className="sr-only">Contracts by risk score</caption>
                    <thead><tr><th scope="col">Contract</th><th scope="col">With</th><th scope="col">Status</th><th scope="col" className="num">Value</th><th scope="col" className="num">Score</th><th scope="col">Risk</th></tr></thead>
                    <tbody>
                      {data.risk.map((x) => {
                        const [cls, label] = pill(CONTRACT_STATUS, x.status);
                        return (
                          <Fragment key={x.id}>
                            <tr>
                              <td><Link href={`/dashboard/docs/contracts/${x.id}`}>{contractLabel(x.number)}</Link><div className="muted small">{x.title}</div></td>
                              <td>{x.counterparty}</td>
                              <td><span className={`badge ${cls}`}>{label}</span></td>
                              <td className="num">{money(x.value, x.currency)}</td>
                              <td className="num"><strong>{x.score}</strong></td>
                              <td><span className={`badge ${BAND[x.band][0]}`}>{BAND[x.band][1]}</span>{' '}
                                {x.reasons.length > 0 && <button className="small ghost" aria-expanded={open === x.id} onClick={() => setOpen(open === x.id ? null : x.id)}>Why?</button>}</td>
                            </tr>
                            {open === x.id && (
                              <tr><td colSpan={6}>
                                <ul className="small" style={{ margin: 0 }}>{x.reasons.map((r, i) => <li key={i}><strong>+{r.points}</strong> {r.why}</li>)}</ul>
                              </td></tr>
                            )}
                          </Fragment>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              ))}

            {tab === 'signatures' && (data.signatures.length === 0
              ? <div className="card"><EmptyState compact icon="check" tone="done" title="Nobody to chase" line="No contract is waiting for signatures." /></div>
              : (
                <div className="card table-wrap">
                  <table>
                    <caption className="sr-only">Contracts out for signature</caption>
                    <thead><tr><th scope="col">Contract</th><th scope="col">With</th><th scope="col">Sent</th><th scope="col" className="num">Signed</th><th scope="col">Still to sign</th></tr></thead>
                    <tbody>
                      {data.signatures.map((x) => (
                        <tr key={x.id}>
                          <td><Link href={`/dashboard/docs/contracts/${x.id}`}>{contractLabel(x.number)}</Link><div className="muted small">{x.title}</div></td>
                          <td>{x.counterparty}</td>
                          <td>{x.sent_at ? <>{day(x.sent_at)}<div className={`small ${(x.days_waiting ?? 0) > 14 ? '' : 'muted'}`}>{x.days_waiting} days waiting</div></> : <span className="muted">Not sent through e-sign</span>}</td>
                          <td className="num">{x.signers ? `${x.signed} of ${x.signers}` : '-'}</td>
                          <td>{x.waiting_on || <span className="muted">-</span>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ))}

            {tab === 'obligations' && (data.obligations.length === 0
              ? <div className="card"><EmptyState compact icon="check" tone="done" title="Nothing due" line="No open obligations are due in the next 30 days." action={{ label: 'See the calendar', href: '/dashboard/docs/contracts/renewals' }} /></div>
              : (
                <div className="card table-wrap">
                  <table>
                    <caption className="sr-only">Obligations due in the next 30 days</caption>
                    <thead><tr><th scope="col">Due</th><th scope="col">What</th><th scope="col">Who owes it</th><th scope="col">Contract</th><th scope="col">Owner</th></tr></thead>
                    <tbody>
                      {data.obligations.map((o) => (
                        <tr key={o.id}>
                          <td>{day(o.due_date)}<div className="small">{o.overdue ? <span className="badge overdue">Overdue</span> : <span className="muted">{inDays(o.due_date)}</span>}</div></td>
                          <td>{o.title}</td>
                          <td>{o.party === 'us' ? 'We do' : 'They do'}</td>
                          <td><Link href={`/dashboard/docs/contracts/${o.contract_id}`}>{contractLabel(o.number)}</Link><div className="muted small">{o.counterparty}</div></td>
                          <td>{o.owner || <span className="muted">Nobody</span>}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              ))}

            {tab === 'numbers' && (
              <div className="grid two">
                <div className="card table-wrap">
                  <h2>By status</h2>
                  {data.by_status.length === 0 ? <p className="muted">No contracts yet.</p> : (
                    <table>
                      <thead><tr><th scope="col">Status</th><th scope="col" className="num">Contracts</th><th scope="col" className="num">Value</th></tr></thead>
                      <tbody>{data.by_status.map((s) => <tr key={s.status}><td>{pill(CONTRACT_STATUS, s.status)[1]}</td><td className="num">{s.count}</td><td className="num">{money(s.value)}</td></tr>)}</tbody>
                    </table>
                  )}
                </div>
                <div className="card table-wrap">
                  <h2>Active, by kind</h2>
                  {data.by_kind.length === 0 ? <p className="muted">No active contracts.</p> : (
                    <table>
                      <thead><tr><th scope="col">Kind</th><th scope="col" className="num">Contracts</th><th scope="col" className="num">Value</th></tr></thead>
                      <tbody>{data.by_kind.map((k) => <tr key={k.kind}><td>{KIND_LABEL[k.kind] || k.kind}</td><td className="num">{k.count}</td><td className="num">{money(k.value)}</td></tr>)}</tbody>
                    </table>
                  )}
                  <p className="muted small">{data.totals.auto_renew} active {data.totals.auto_renew === 1 ? 'contract renews' : 'contracts renew'} on its own. Values are added as saved, without converting currencies.</p>
                </div>
              </div>
            )}
          </>
        )}
    </div>
  );
}
