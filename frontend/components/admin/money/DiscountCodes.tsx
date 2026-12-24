import { useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { formatDate, today } from '@/lib/api';
import { CODE_STATE, type PlanCode, codeLasts, codeState, codeWorth, planMoneyApi } from '@/lib/planMoney';
import { Section, errorText } from '../AdminKit';
import CodeDialog from './CodeDialog';

type Ask = { kind: 'new' } | { kind: 'edit' | 'stop'; code: PlanCode };
const kept = (c: PlanCode) => ({ note: c.note, last_day: c.last_day, max_companies: c.max_companies });

// Money > Discount codes. A company types a code on its Plan & billing page once it has its price.
export default function DiscountCodes() {
  const [rows, setRows] = useState<PlanCode[] | null>(null);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState<Ask | null>(null);
  const load = useCallback(() => planMoneyApi.codes().then((r) => { setRows(r); setError(''); }).catch((err) => setError(errorText(err))), []);
  useEffect(() => { load(); }, [load]);

  if (error) return <ErrorNotice title="We couldn’t load the codes" message={error} onRetry={load} />;
  if (!rows) return <SkeletonTable rows={4} />;
  const done = (text: string) => { setAsk(null); toast.success(text); load(); };
  const restart = async (code: PlanCode) => {
    try { await planMoneyApi.saveCode(code.id, { ...kept(code), active: true }); done(`${code.code} is on again`); } catch (err) { toast.error(errorText(err)); }
  };
  return (
    <Section title="Discount codes" line="A company enters its code on its Plan & billing page once it has its price. One code at a time, and each code once per company.">
      {rows.length > 0 && <div><button type="button" className="primary" onClick={() => setAsk({ kind: 'new' })}>New code</button></div>}
      {!rows.length
        ? <EmptyState compact icon="paid" title="No discount codes yet" line="Make one to give new or loyal customers a lower price for a while." action={{ label: 'New code', onClick: () => setAsk({ kind: 'new' }) }} />
        : <Codes rows={rows} onAsk={setAsk} onRestart={restart} />}
      {(ask?.kind === 'new' || ask?.kind === 'edit') && <CodeDialog code={ask.kind === 'edit' ? ask.code : null} onClose={() => setAsk(null)} onDone={done} />}
      {ask?.kind === 'stop' && (
        <PlatformAskModal title={`Stop ${ask.code.code}`} line="Nobody new can use it. Companies that already have it keep their discount." confirm="Stop code" danger fields={[]} onClose={() => setAsk(null)}
          onSubmit={async () => { await planMoneyApi.saveCode(ask.code.id, { ...kept(ask.code), active: false }); done(`${ask.code.code} is stopped`); }} />
      )}
    </Section>
  );
}

function Codes({ rows, onAsk, onRestart }: { rows: PlanCode[]; onAsk: (ask: Ask) => void; onRestart: (code: PlanCode) => void }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Code</th><th scope="col">Discount</th><th scope="col">Used by</th><th scope="col">Last day</th><th scope="col">Now</th><th scope="col" aria-label="Change" /></tr></thead>
        <tbody>
          {rows.map((c) => {
            const state = CODE_STATE[codeState(c, today())];
            return (
              <tr key={c.id}>
                <td style={{ whiteSpace: 'normal', minWidth: 140 }}><strong>{c.code}</strong>{c.note && <span className="muted small" style={{ display: 'block' }}>{c.note}</span>}</td>
                <td>{codeWorth(c)}<span className="muted small" style={{ display: 'block' }}>For {codeLasts(c.payments)}</span></td>
                <td>{c.used}{c.max_companies !== null && ` of ${c.max_companies}`}{c.only_company && <span className="muted small" style={{ display: 'block' }}>Only {c.only_company}</span>}</td>
                <td>{c.last_day ? formatDate(c.last_day) : 'No end date'}</td>
                <td><span className={`badge ${state.badge}`}>{state.text}</span></td>
                <td>
                  <div style={{ display: 'flex', flexWrap: 'wrap', gap: 6 }}>
                    <button type="button" className="small" aria-label={`Change ${c.code}`} onClick={() => onAsk({ kind: 'edit', code: c })}>Change</button>
                    {c.active ? <button type="button" className="small" aria-label={`Stop ${c.code}`} onClick={() => onAsk({ kind: 'stop', code: c })}>Stop</button>
                      : <button type="button" className="small" aria-label={`Start ${c.code}`} onClick={() => onRestart(c)}>Start</button>}
                  </div>
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );
}
