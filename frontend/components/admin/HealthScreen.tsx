import Link from 'next/link';
import { useCallback, useEffect, useRef, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import { Env, usd } from '@/lib/platformAdmin';
import {
  AGENT_LABEL, BAND_LABEL, BAND_PILL, Draft, Health, HealthAccount, Signals,
  healthApi, measuredLine, pointsLine, trendLine
} from '@/lib/customerHealth';
import a from '@/styles/access.module.css';
import { Banner, EnvTabs, Kpi, Section, errorText } from './AdminKit';

// Customer health: a score from 0 to 100 per customer from fixed rules, each with its reason; who might leave or grow,
// renewals due in 60 days, and drafts waiting for a person.
// Drafts are never sent; approving one only records that a person agrees.
export default function HealthScreen() {
  const [env, setEnv] = useState<Env>('live');
  const [health, setHealth] = useState<Health | null>(null);
  const [signals, setSignals] = useState<Signals | null>(null);
  const [drafts, setDrafts] = useState<Draft[] | null>(null);
  const [error, setError] = useState('');
  const [open, setOpen] = useState<string | null>(null);
  const [deciding, setDeciding] = useState<{ draft: Draft; decision: 'approved' | 'rejected' } | null>(null);
  const seq = useRef(0);

  const load = useCallback(() => {
    const mine = ++seq.current;
    setError('');
    return Promise.all([healthApi.health(env), healthApi.signals(env), healthApi.drafts(env, 'pending')])
      .then(([h, s, d]) => { if (mine === seq.current) { setHealth(h); setSignals(s); setDrafts(d); } })
      .catch((err) => { if (mine === seq.current) setError(errorText(err)); });
  }, [env]);
  useEffect(() => { setHealth(null); setSignals(null); setDrafts(null); load(); }, [load]);

  const decide = async (v: Record<string, string>) => {
    if (!deciding) return;
    const { draft, decision } = deciding;
    await healthApi.decide(draft.id, decision, v.note);
    setDeciding(null);
    toast.success(decision === 'approved' ? 'Approved: nothing was sent' : 'Rejected');
    await load();
  };

  return (
    <div className="stack">
      <div className={a.row} style={{ justifyContent: 'space-between', alignItems: 'center', flexWrap: 'wrap', gap: 8 }}>
        <EnvTabs env={env} onChange={setEnv} />
        {health?.as_of && <span className="muted small">Scored nightly · last run {new Date(health.as_of).toLocaleString()}</span>}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!health && !error && <SkeletonTable rows={6} />}
      {health && (
        <div className="card stack">
          <Summary health={health} />
          <Accounts health={health} open={open} onToggle={(id) => setOpen(open === id ? null : id)} />
          <Rules health={health} />
        </div>
      )}
      {signals && drafts && (
        <div className="card stack">
          <SignalList signals={signals} />
          <DraftList drafts={drafts} onDecide={(draft, decision) => setDeciding({ draft, decision })} />
        </div>
      )}
      {deciding && (
        <PlatformAskModal
          title={deciding.decision === 'approved' ? 'Approve this draft' : 'Reject this draft'}
          line={deciding.decision === 'approved' ? 'This records that you agree. Nothing is sent and nothing changes; you act on it yourself.' : 'The draft is closed and kept for the record.'}
          confirm={deciding.decision === 'approved' ? 'Approve' : 'Reject'} danger={deciding.decision === 'rejected'}
          fields={[{ key: 'note', label: 'Note' }]}
          validate={(v) => (v.note.length > 1000 ? { note: '1,000 characters at most.' } : null)}
          onSubmit={decide} onClose={() => setDeciding(null)}
        />
      )}
    </div>
  );
}

function Summary({ health }: { health: Health }) {
  const b = health.bands;
  const one = health.accounts.length === 0
    ? `No ${health.environment} companies on a trial or contract yet`
    : `${b?.at_risk ?? 0} at risk, ${b?.watch ?? 0} to watch, ${b?.healthy ?? 0} healthy`;
  return (
    <Section title="Health" line={one}>
      <div className={a.kpis}>
        <Kpi value={String(b?.at_risk ?? 0)} label="At risk" hint="Score under 40" bad={(b?.at_risk ?? 0) > 0} />
        <Kpi value={String(b?.watch ?? 0)} label="Watch" hint="Score 40-69" />
        <Kpi value={String(b?.healthy ?? 0)} label="Healthy" hint="Score 70 or more" />
        <Kpi value={String(b?.not_enough_history ?? 0)} label="Not enough history" hint="Under 30 days old" />
      </div>
    </Section>
  );
}

function Accounts({ health, open, onToggle }: { health: Health; open: string | null; onToggle: (id: string) => void }) {
  if (!health.accounts.length) {
    return (
      <EmptyState compact icon="chart" title="No customers to score yet"
        line="A company gets a score each night once it is on a trial or a signed contract, with the reason for each point." />
    );
  }
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Company</th><th scope="col">Health</th><th scope="col" className="num">Score</th><th scope="col">Trend</th><th scope="col">Why</th></tr></thead>
        <tbody>
          {health.accounts.map((acc) => (
            <AccountRow key={acc.account_id} acc={acc} expanded={open === acc.account_id} onToggle={() => onToggle(acc.account_id)} />
          ))}
        </tbody>
      </table>
    </div>
  );
}

function AccountRow({ acc, expanded, onToggle }: { acc: HealthAccount; expanded: boolean; onToggle: () => void }) {
  const weakest = acc.factors.filter((f) => f.points != null).sort((x, y) => (x.points! * x.weight) - (y.points! * y.weight))[0];
  return (
    <>
      <tr>
        <td>{acc.name}{acc.country && <span className="muted small"> · {acc.country}</span>}</td>
        <td><StatusPill status={BAND_PILL[acc.band]} label={BAND_LABEL[acc.band]} /></td>
        <td className="num">{acc.score ?? '—'}</td>
        <td className="small">{trendLine(acc.score, acc.score_30d_ago)}</td>
        <td>
          <button type="button" className="link" aria-expanded={expanded} onClick={onToggle}>
            {expanded ? 'Hide reasons' : weakest ? weakest.reason : 'Show reasons'}
          </button>
        </td>
      </tr>
      {expanded && (
        <tr>
          <td colSpan={5}>
            <p className="muted small" style={{ margin: '0 0 6px' }}>{measuredLine(acc)}</p>
            <ul style={{ margin: 0, paddingLeft: 18 }}>
              {acc.factors.map((f) => (
                <li key={f.factor} className="small">
                  <strong>{f.label}</strong> ({f.weight}% weight): {pointsLine(f)}. {f.reason}
                </li>
              ))}
            </ul>
          </td>
        </tr>
      )}
    </>
  );
}

function Rules({ health }: { health: Health }) {
  return (
    <details>
      <summary className="small">How the score is worked out ({health.rules.length} rules, weights add up to 100)</summary>
      <ul style={{ margin: '8px 0 0', paddingLeft: 18 }}>
        {health.rules.map((r) => <li key={r.factor} className="small"><strong>{r.label} ({r.weight})</strong>: {r.rule}</li>)}
      </ul>
      <p className="muted small">Bands: 70+ healthy, 40-69 watch, under 40 at risk. A rule with no data yet is left out and the score uses the rules that were measured. Rules only, no AI.</p>
    </details>
  );
}

function SignalList({ signals }: { signals: Signals }) {
  const churn = signals.signals.filter((s) => s.signal === 'churn');
  const grow = signals.signals.filter((s) => s.signal === 'expansion');
  return (
    <Section title="Warning signs and chances" line={`${churn.length} might leave, ${grow.length} ready to grow, ${signals.renewals.length} renewals due in 60 days`}>
      {signals.ai_stopped && <Banner tone="warn">The AI stop is on for the whole platform, so no new drafts are being made. <Link href="/dashboard/platform/ai-stop">Open AI stop</Link></Banner>}
      {!signals.signals.length && !signals.renewals.length ? (
        <p className="muted small" style={{ margin: 0 }}>Nothing to report.</p>
      ) : (
        <ul style={{ margin: 0, paddingLeft: 18 }}>
          {churn.map((s, i) => <li key={`${s.account_id}:${s.kind}:${i}`} className="small"><strong>Might leave</strong> · {s.name}: {s.reason}</li>)}
          {grow.map((s, i) => <li key={`${s.account_id}:${s.kind}:${i}`} className="small"><strong>Ready to grow</strong> · {s.name}: {s.reason}</li>)}
          {signals.renewals.map((r) => (
            <li key={r.contract_id} className="small"><strong>Renewal</strong> · {r.name}: {r.plan_name}, {r.monthly_usd !== undefined && `${usd(r.monthly_usd)} a month, `}paid until {formatDate(r.ends_on)} ({r.days_left} days)</li>
          ))}
        </ul>
      )}
      {signals.not_measured.map((n) => <p key={n} className="muted small" style={{ margin: 0 }}>Not measured: {n}</p>)}
    </Section>
  );
}

function DraftList({ drafts, onDecide }: { drafts: Draft[]; onDecide: (d: Draft, decision: 'approved' | 'rejected') => void }) {
  return (
    <Section title="Drafts waiting for you" line="Written from fixed templates. Nothing here is ever sent; approving only records that you agree.">
      {!drafts.length ? (
        <p className="muted small" style={{ margin: 0 }}>No drafts waiting.</p>
      ) : (
        <ul style={{ listStyle: 'none', margin: 0, padding: 0 }} className="stack">
          {drafts.map((d) => (
            <li key={d.id} className="card" style={{ padding: 12 }}>
              <div className={a.row} style={{ justifyContent: 'space-between', gap: 8, flexWrap: 'wrap' }}>
                <strong>{d.title}</strong>
                <span className="muted small">{AGENT_LABEL[d.agent]} · expires {formatDate(d.expires_at)}</span>
              </div>
              <p className="small" style={{ whiteSpace: 'pre-wrap', margin: '6px 0' }}>{d.body}</p>
              <div className={a.row} style={{ gap: 8 }}>
                <button type="button" className="small primary" onClick={() => onDecide(d, 'approved')}>Approve</button>
                <button type="button" className="small ghost" onClick={() => onDecide(d, 'rejected')}>Reject</button>
              </div>
            </li>
          ))}
        </ul>
      )}
    </Section>
  );
}
