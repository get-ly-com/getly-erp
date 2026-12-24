import { useCallback, useEffect, useRef, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate, today } from '@/lib/api';
import { Env, num } from '@/lib/platformAdmin';
import { Agreement, BillingProblem, BillingTruth, FIXES, Fix, NEXT_STEP, PROBLEM, watchApi } from '@/lib/platformWatch';
import a from '@/styles/access.module.css';
import { Banner, Kpi, Section, errorText } from '../AdminKit';

type Ask = { kind: Fix | 'end'; id: string; company: string; reason?: string; until?: string | null };
const FIX_LABEL: Record<Fix, string> = { to_paid: 'Move to the paid plan', to_free: 'Move to the free plan', agree: 'Free by agreement' };

// Money > Billing check. Does each company's plan match what it really pays? It changes nothing by itself.
export default function BillingCheck({ env }: { env: Env }) {
  const [data, setData] = useState<BillingTruth | null>(null);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState<Ask | null>(null);
  const latest = useRef(0);

  const load = useCallback(async () => {
    const mine = ++latest.current;
    setError('');
    try {
      const next = await watchApi.billing(env);
      if (mine === latest.current) setData(next);
    } catch (err) { if (mine === latest.current) setError(errorText(err)); }
  }, [env]);
  useEffect(() => { setData(null); load(); }, [load]);

  if (error) return <ErrorNotice title="We couldn’t check the billing" message={error} onRetry={load} />;
  if (!data) return <SkeletonTable rows={5} />;
  const serious = data.problems.filter((p) => p.serious);
  const others = data.problems.filter((p) => !p.serious);
  const act = (p: BillingProblem, kind: Fix) => setAsk({ kind, id: p.tenant_id, company: p.company });
  return (
    <div className="stack">
      <div className={a.kpis}>
        <Kpi value={num(data.checked)} label="Companies checked" />
        <Kpi value={num(serious.length)} label="Need fixing" bad={serious.length > 0} />
        <Kpi value={num(others.length)} label="Worth a look" />
      </div>
      <Banner>This compares each plan with the payments recorded in ErpJoy. It doesn’t ask Stripe, so a refund made on Stripe’s own site is not seen. Refund under Plan payments instead. {env === 'live' ? 'New problems that need fixing are sent to you each morning.' : 'You get no messages about test companies.'}</Banner>
      {!data.problems.length && <EmptyState compact tone="done" title="Plans and payments match" line="Every company here is on the plan it pays for." />}
      {serious.length > 0 && <Section title="Need fixing"><Problems rows={serious} onAct={act} /></Section>}
      {others.length > 0 && <Section title="Worth a look"><Problems rows={others} onAct={act} /></Section>}
      <Agreements rows={data.agreements} onAsk={setAsk} />
      {ask && <AskDialog ask={ask} onClose={() => setAsk(null)} onDone={(text) => { setAsk(null); toast.success(text); load(); }} />}
    </div>
  );
}

function Problems({ rows, onAct }: { rows: BillingProblem[]; onAct: (p: BillingProblem, kind: Fix) => void }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Company</th><th scope="col">Problem</th><th scope="col">What to do</th></tr></thead>
        <tbody>
          {rows.map((p) => (
            <tr key={`${p.tenant_id}-${p.problem}`}>
              <td style={{ fontWeight: 600 }}>{p.company}</td>
              <td style={{ whiteSpace: 'normal', minWidth: 220 }}>{PROBLEM[p.problem]}<span className="muted small" style={{ display: 'block' }}>{p.detail}</span></td>
              <td style={{ whiteSpace: 'normal', minWidth: 190 }}>
                {NEXT_STEP[p.problem] && <span className="small">{NEXT_STEP[p.problem]}</span>}
                <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                  {FIXES[p.problem].map((kind) => <button key={kind} type="button" className="small" aria-label={`${FIX_LABEL[kind]}: ${p.company}`} onClick={() => onAct(p, kind)}>{FIX_LABEL[kind]}</button>)}
                </div>
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

function Agreements({ rows, onAsk }: { rows: Agreement[]; onAsk: (ask: Ask) => void }) {
  if (!rows.length) return null;
  return (
    <Section title="Free by agreement" line="These companies are not reported for being on the paid plan without paying.">
      <div className="table-wrap">
        <table className="table">
          <thead><tr><th scope="col">Company</th><th scope="col">Why</th><th scope="col">Until</th><th scope="col" aria-label="Change" /></tr></thead>
          <tbody>
            {rows.map((g) => (
              <tr key={g.tenant_id}>
                <td style={{ fontWeight: 600 }}>{g.company}</td><td style={{ whiteSpace: 'normal', minWidth: 160 }}>{g.reason}</td>
                <td>{g.until ? formatDate(g.until) : 'No end date'} {g.ended && <span className="badge rejected">Ended</span>}</td>
                <td>
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                    <button type="button" className="small" aria-label={`Change: ${g.company}`} onClick={() => onAsk({ kind: 'agree', id: g.tenant_id, company: g.company, reason: g.reason, until: g.until })}>Change</button>
                    <button type="button" className="small" aria-label={`End: ${g.company}`} onClick={() => onAsk({ kind: 'end', id: g.tenant_id, company: g.company })}>End</button>
                  </div>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </Section>
  );
}

const why = { key: 'why', label: 'Why?', required: true };
const wordy = (text: string): Record<string, string> => (text.trim().length < 3 || text.trim().length > 300 ? { why: 'Say why in 3 to 300 letters.' } : {});

function AskDialog({ ask, onDone, onClose }: { ask: Ask; onDone: (text: string) => void; onClose: () => void }) {
  if (ask.kind === 'end') return (
    <PlatformAskModal title={`End the agreement with ${ask.company}`} line="Its plan doesn’t change. If it doesn’t pay, it shows up in this check again." confirm="End agreement" fields={[]} onClose={onClose}
      onSubmit={async () => { await watchApi.agree(ask.id, '', ''); onDone('Agreement ended'); }} />
  );
  if (ask.kind === 'agree') return (
    <PlatformAskModal title={`${ask.company} is free by agreement`} line="It keeps the paid plan without paying, and this check stops reporting it until the last day." confirm="Save" onClose={onClose}
      fields={[{ ...why, initial: ask.reason }, { key: 'until', label: 'Last day', type: 'date', min: today(), initial: ask.until || '', help: 'Leave empty for no end date.' }]}
      validate={(v) => ({ ...wordy(v.why), ...(v.until && v.until < today() ? { until: 'Choose a day that has not passed.' } : {}) })}
      onSubmit={async (v) => { await watchApi.agree(ask.id, v.why.trim(), v.until); onDone('Agreement saved'); }} />
  );
  const paid = ask.kind === 'to_paid';
  return (
    <PlatformAskModal title={`Move ${ask.company} to the ${paid ? 'paid' : 'free'} plan`} confirm="Change plan" danger={!paid} fields={[why]} validate={(v) => wordy(v.why)} onClose={onClose}
      line={paid ? 'What it pays for opens straight away. Its card subscription doesn’t change.' : 'Paid modules lock straight away and its people see the free plan. Nothing is deleted, and you can move it back.'}
      onSubmit={async (v) => { await watchApi.setPlan(ask.id, paid ? 'paid' : 'free', v.why.trim()); onDone(`${ask.company} is on the ${paid ? 'paid' : 'free'} plan`); }} />
  );
}
