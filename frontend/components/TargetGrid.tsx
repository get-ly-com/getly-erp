import { FocusEvent, useRef, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import {
  Amount, Period, YearData, blankYear, changedRows, gridFrom, nameOf, parseAmount, periodLabels, setPeriod, setYearTotal, showAmount, sumMonths, toPeriods
} from '@/lib/salesTargets';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/sales-targets.module.css';

// Everyone's targets for a year in one grid. A year total is split evenly; one button saves it all.
export default function TargetGrid({ data, period, onSaved, onDirty }: {
  data: YearData; period: Period; onSaved: () => Promise<void>; onDirty: (dirty: boolean) => void;
}) {
  const [grid, setGrid] = useState(() => gridFrom(data));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const table = useRef<HTMLTableElement>(null);
  const labels = periodLabels(period, data.year);
  const people = data.people.filter(({ user_id }) => grid[user_id]);
  const others = data.people.filter(({ user_id, member }) => member && !grid[user_id]);
  const peopleMonths = blankYear().map((_, m) => sumMonths(people.map(({ user_id }) => grid[user_id][m])));

  const change = (next: Record<string, Amount[]>) => { setGrid(next); onDirty(true); };
  const setRow = (id: string, months: Amount[]) => change({ ...grid, [id]: months });
  const remove = (id: string) => change(Object.fromEntries(Object.entries(grid).filter(([key]) => key !== id)));

  const save = () => run(async () => {
    const wrong = table.current?.querySelector<HTMLInputElement>('input[aria-invalid]');
    if (wrong) {
      setError('Fix the amount marked in red. Targets are numbers of 0 or more, like 1500 or 1,500.50.');
      wrong.focus();
      return;
    }
    try {
      const rows = changedRows(data, grid);
      if (rows.length) await rpc('crm', 'save_sales_targets', { p_year: data.year, p_rows: rows });
      setError('');
      onDirty(false);
      toast.success('Targets saved', { detail: `Everyone's ${data.year} targets are up to date.` });
      await onSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });

  // Targets of someone who left stay for the record: they can be removed, not changed
  const row = (id: string, name: string, removable: boolean, locked = !data.can_edit || busy) => (
    <tr key={id || 'company'}>
      <td className="wrap">{name}</td>
      <td className={`num ${s.total}`}>
        <AmountInput label={`${name}, year total`} value={sumMonths(grid[id])} disabled={locked} onChange={(amount) => setRow(id, setYearTotal(amount))} />
      </td>
      {period !== 'year' && toPeriods(grid[id], period).map((value, i) => (
        <td key={labels[i]} className="num">
          <AmountInput label={`${name}, ${labels[i]}`} value={value} disabled={locked} onChange={(amount) => setRow(id, setPeriod(grid[id], period, i, amount))} />
        </td>
      ))}
      <td>{removable && data.can_edit && <button type="button" className="small ghost" disabled={busy} aria-label={`Remove ${name}`} onClick={() => remove(id)}>Remove</button>}</td>
    </tr>
  );

  return (
    <div className="card stack">
      <p className="muted" style={{ margin: 0 }}>
        Type an amount per {period}, or type a year total to split it evenly. Amounts are in {data.currency}, before tax.
      </p>
      <div className="table-wrap">
        <table className={s.grid} ref={table}>
          <thead><tr><th>Salesperson</th><th className="num">Year total</th>{period !== 'year' && labels.map((label) => <th key={label} className="num">{label}</th>)}<th aria-label="Actions" /></tr></thead>
          <tbody>
            {people.map((person) => row(person.user_id, nameOf(person), true, !data.can_edit || busy || !person.member))}
            {people.length > 1 && (
              <tr className={s.sumRow}>
                <td>Everyone added up</td>
                <td className="num">{money(sumMonths(peopleMonths) || 0, data.currency)}</td>
                {period !== 'year' && toPeriods(peopleMonths, period).map((value, i) => <td key={labels[i]} className="num">{value === null ? '-' : money(value, data.currency)}</td>)}
                <td />
              </tr>
            )}
            {row('', 'Whole company (optional)', false)}
          </tbody>
        </table>
      </div>
      {data.can_edit && others.length > 0 && (
        <label style={{ maxWidth: 320 }}>Add a salesperson
          <select value="" disabled={busy} onChange={(e) => e.target.value && setRow(e.target.value, blankYear())}>
            <option value="">Choose a person</option>
            {others.map((person) => <option key={person.user_id} value={person.user_id}>{nameOf(person)}</option>)}
          </select>
        </label>
      )}
      <p className="muted small" style={{ margin: 0 }}>Leave the company row blank to use everyone added up.</p>
      <ErrorNotice message={error} />
      {data.can_edit
        ? <div className="form-actions"><button type="button" className="primary" disabled={busy} onClick={save}>{busy ? 'Saving…' : 'Save all targets'}</button></div>
        : <p className="muted">Only owners and admins can change targets.</p>}
    </div>
  );
}

// Keeps what is being typed, and hands over the amount when the person leaves the box or presses Enter
function AmountInput({ label, value, disabled, onChange }: { label: string; value: Amount; disabled: boolean; onChange: (amount: Amount) => void }) {
  const [text, setText] = useState<string | null>(null);
  const bad = text !== null && parseAmount(text) === undefined;
  // A wrong amount stays as typed until it is fixed. A right one is selected, so typing replaces it
  const start = (event: FocusEvent<HTMLInputElement>) => {
    if (text !== null) return;
    setText(value === null ? '' : String(value));
    const box = event.target;
    requestAnimationFrame(() => { if (document.activeElement === box) box.select(); });
  };
  const done = () => {
    if (text === null || bad) return;
    const amount = parseAmount(text) as Amount;
    if (amount !== value) onChange(amount);
    setText(null);
  };
  return (
    <input inputMode="decimal" aria-label={label} aria-invalid={bad || undefined} title={bad ? 'Enter a number of 0 or more, like 1500 or 1,500.50' : undefined} placeholder="None" disabled={disabled}
      value={text ?? (showAmount(value))} onFocus={start}
      onChange={(e) => setText(e.target.value)} onBlur={done} onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); e.currentTarget.blur(); } }} />
  );
}
