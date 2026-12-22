import { useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import PlatformAskModal from '@/components/admin/PlatformAskModal';
import { COST_LINES, CostLine, CostMonth, costProblems, moneyApi, monthLabel, usd0 } from '@/lib/platformMoney';
import { Section } from '../AdminKit';

// Money → Our costs. What ErpJoy spent each month, by line, from the books. Used by the cost per customer numbers. Blank means "not entered", which is different from 0. Every save is audited.
export default function CostEntry() {
  const [rows, setRows] = useState<CostMonth[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<{ month: string; line: CostLine } | null>(null);
  const load = useCallback(() => moneyApi.costMonths(12).then((r) => { setRows(r || []); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);

  const save = async (v: Record<string, string>) => {
    if (!editing) return;
    const target = editing;
    setEditing(null);
    try {
      const amount = v.amount.trim() === '' ? null : Number(v.amount);
      await moneyApi.saveCost(`${target.month}-01`, target.line, amount, v.note);
      toast.success(amount == null ? 'Line cleared' : 'Cost saved');
      await load();
    } catch (err: any) { toast.error(err.message); }
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!rows) return <SkeletonTable rows={6} />;
  const current = editing && rows.find((r) => r.month === editing.month)?.lines[editing.line];
  const lineInfo = editing && COST_LINES.find((l) => l.key === editing.line);

  return (
    <div className="card stack">
      <Section title="Monthly costs" line="From your books, in US dollars. Choose a cell to enter or change it. Hosting, AI, payment fees and support are the cost of serving customers. Sales and marketing are the cost of winning them.">
        <div className="table-wrap">
          <table className="table">
            <thead><tr>
              <th scope="col">Month</th>
              {COST_LINES.map((l) => <th key={l.key} scope="col" className="num" title={l.help}>{l.label}</th>)}
              <th scope="col" className="num">Total</th>
              <th scope="col" className="num" title="Month-end spend entered under Summary, Cash">Bank spend</th>
            </tr></thead>
            <tbody>
              {rows.map((r) => (
                <tr key={r.month}>
                  <th scope="row">{monthLabel(r.month)}</th>
                  {COST_LINES.map((l) => {
                    const cell = r.lines[l.key];
                    return (
                      <td key={l.key} className="num">
                        <button type="button" className="link" onClick={() => setEditing({ month: r.month, line: l.key })}
                          aria-label={`${l.label}, ${monthLabel(r.month)}: ${cell ? usd0(cell.amount) : 'not entered'}. Change`}
                          title={cell?.note || undefined}>
                          {cell ? usd0(cell.amount) : <span className="muted">—</span>}
                        </button>
                      </td>
                    );
                  })}
                  <td className="num">{r.total == null ? <span className="muted">—</span> : usd0(r.total)}</td>
                  <td className="num">{r.bank_spend == null ? <span className="muted">—</span> : usd0(r.bank_spend)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <p className="muted small" style={{ margin: 0 }}>If the total differs from the bank spend, something is not entered yet or sits under Other.</p>
      </Section>
      {editing && lineInfo && (
        <PlatformAskModal
          title={`${lineInfo.label}, ${monthLabel(editing.month)}`} line={lineInfo.help} confirm="Save"
          fields={[
            { key: 'amount', label: 'Amount (USD)', type: 'number', min: 0, initial: current ? String(current.amount) : '', help: 'Leave blank to clear the line.' },
            { key: 'note', label: 'Note', initial: current?.note || '' }
          ]}
          validate={(v) => {
            const { month, ...rest } = costProblems({ month: editing.month, amount: v.amount, note: v.note });
            const e: Record<string, string> = month ? { ...rest, amount: month } : rest;
            return Object.keys(e).length ? e : null;
          }}
          onSubmit={save} onClose={() => setEditing(null)}
        />
      )}
    </div>
  );
}
