import { useCallback, useEffect, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate } from '@/lib/api';
import { Contract, STATUS_LABEL, revenueApi } from '@/lib/platformRevenue';
import { ContractVersion, moneyApi, termsProblems, usd0 } from '@/lib/platformMoney';
import a from '@/styles/access.module.css';
import { Section } from '../AdminKit';

type History = { versions: ContractVersion[]; pauses: { paused_on: string; resumed_on: string | null }[] };

const KIND_LABEL: Record<ContractVersion['kind'], string> = {
  backfill: 'Terms when we started keeping history', initial: 'First terms', save: 'Saved', change: 'Changed from a day', correction: 'Correction'
};

// Money → Price history. A signed contract's price changes are kept as versions, so an upgrade or downgrade counts from
// its day instead of rewriting the past.
export default function ContractHistory() {
  const [rows, setRows] = useState<Contract[] | null>(null);
  const [error, setError] = useState('');
  const [historyError, setHistoryError] = useState('');
  const [picked, setPicked] = useState<string>('');
  const [history, setHistory] = useState<History | null>(null);
  const [asking, setAsking] = useState<'change' | 'correction' | null>(null);
  const load = useCallback(() => revenueApi.contracts().then((r) => { setRows(r || []); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const seq = useRef(0);
  const loadHistory = useCallback((id: string) => {
    const mine = ++seq.current;   // a slow answer for a contract no longer chosen is dropped
    setHistory(null);
    setHistoryError('');
    if (id) moneyApi.versions(id).then((h) => { if (mine === seq.current) setHistory(h); }).catch((err) => { if (mine === seq.current) setHistoryError(err.message); });
  }, []);
  useEffect(() => { loadHistory(picked); }, [picked, loadHistory]);

  const contract = rows?.find((r) => r.id === picked) || null;
  const today = new Date().toISOString().slice(0, 10);

  const submit = async (v: Record<string, string>) => {
    if (!contract || !asking) return;
    const kind = asking;
    setAsking(null);
    const p: Record<string, unknown> = { id: contract.id, kind, reason: v.reason.trim() };
    if (kind === 'change') p.effective_on = v.effective_on;
    if (v.monthly.trim()) p.monthly = Number(v.monthly);
    if (v.list_monthly.trim()) p.list_monthly = Number(v.list_monthly);
    if (v.seats.trim()) p.seats = Number(v.seats);
    try {
      await moneyApi.changeTerms(p);
      toast.success('Terms saved. Past months are recalculated within 15 minutes.');
      await load();
      loadHistory(contract.id);
    } catch (err: any) { toast.error(err.message); }
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!rows) return <SkeletonTable rows={4} />;
  const running = contract && ['active', 'paused'].includes(contract.status);

  return (
    <div className="card stack">
      <Section title="Price history" line="Upgrades, downgrades and seat changes from the day they start. A correction fixes terms entered wrong without counting as a change.">
        <label>Contract
          <select value={picked} onChange={(e) => setPicked(e.target.value)}>
            <option value="">Choose a contract</option>
            {rows.map((r) => <option key={r.id} value={r.id}>{r.company} · {r.plan_name} · {STATUS_LABEL[r.status]}</option>)}
          </select>
        </label>
        {rows.length === 0 && <p className="muted small" style={{ margin: 0 }}>No contracts yet. Add one under Contracts.</p>}
        {contract && (
          <div className={a.row}>
            <button type="button" className="primary" disabled={!running} onClick={() => setAsking('change')}
              title={running ? undefined : 'Only a signed, running contract changes from a day. Edit a quote or trial under Contracts.'}>Change terms from a day</button>
            <button type="button" className="ghost" onClick={() => setAsking('correction')}>Correct the current terms</button>
          </div>
        )}
        {contract && historyError && <ErrorNotice title="The history didn’t load" message={historyError} onRetry={() => loadHistory(contract.id)} />}
        {contract && !history && !historyError && <SkeletonTable rows={3} />}
        {history && (
          <div className="table-wrap">
            <table className="table">
              <thead><tr><th scope="col">Version</th><th scope="col">Applies from</th><th scope="col">What</th><th scope="col">Plan</th>
                <th scope="col" className="num">Price</th><th scope="col" className="num">In USD</th><th scope="col" className="num">Seats</th><th scope="col">Why</th></tr></thead>
              <tbody>
                {history.versions.map((v) => (
                  <tr key={v.version}>
                    <td>{v.version}</td>
                    <td>{v.effective_on ? formatDate(v.effective_on) : 'The start'}</td>
                    <td>{KIND_LABEL[v.kind]}</td>
                    <td>{v.plan_name}</td>
                    <td className="num">{Number(v.monthly).toLocaleString(undefined, { style: 'currency', currency: v.currency })}</td>
                    <td className="num">{usd0(v.monthly_usd)}</td>
                    <td className="num">{v.seats ?? '—'}</td>
                    <td className="small">{v.reason || ''}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        {history && history.pauses.length > 0 && (
          <p className="small muted" style={{ margin: 0 }}>
            Paused: {history.pauses.map((p) => `${formatDate(p.paused_on)} → ${p.resumed_on ? formatDate(p.resumed_on) : 'still paused'}`).join('; ')}
          </p>
        )}
      </Section>
      {asking && contract && (
        <PlatformAskModal
          title={asking === 'change' ? `Change terms: ${contract.company}` : `Correct terms: ${contract.company}`}
          line={asking === 'change'
            ? 'The new terms apply from the day you choose; months before keep the old price. Leave a field blank to keep it.'
            : 'For terms entered wrong. Replaces the terms in force from the day they began; it is not counted as an upgrade or downgrade.'}
          confirm="Save terms"
          fields={[
            ...(asking === 'change' ? [{ key: 'effective_on', label: 'First day of the new terms (YYYY-MM-DD)', initial: today, required: true }] : []),
            { key: 'monthly', label: `Price agreed a month (${contract.currency})`, type: 'number' as const, min: 0, placeholder: String(contract.monthly) },
            { key: 'list_monthly', label: `Price asked a month (${contract.currency})`, type: 'number' as const, min: 0, placeholder: String(contract.list_monthly) },
            { key: 'seats', label: 'Seats', type: 'number' as const, min: 1, placeholder: contract.seats ? String(contract.seats) : '' },
            { key: 'reason', label: 'Why', required: true }
          ]}
          validate={(v) => {
            const e = termsProblems({ kind: asking, effective_on: v.effective_on || '', monthly: v.monthly, list_monthly: v.list_monthly, seats: v.seats, reason: v.reason },
              contract.starts_on, today);
            return Object.keys(e).length ? e : null;
          }}
          onSubmit={submit} onClose={() => setAsking(null)}
        />
      )}
    </div>
  );
}
