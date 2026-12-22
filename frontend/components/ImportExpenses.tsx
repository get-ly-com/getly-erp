import { DATE_FORMATS } from '@/lib/csv';
import { importAmount, importDate } from '@/lib/importLists';

// The parts of the Import screen that only expenses need, because they are booked as they are saved.

export function ExpenseDateOrder({ value, disabled, onChange }: { value: string; disabled: boolean; onChange: (format: string) => void }) {
  return (
    <label>Dates are written as
      <select value={value} disabled={disabled} onChange={(e) => onChange(e.target.value)}>
        <option value="" disabled>Choose the date order</option>
        {DATE_FORMATS.map((format) => <option key={format} value={format}>{format}</option>)}
      </select>
    </label>
  );
}

export function ExpenseNotice({ needsDateOrder }: { needsDateOrder: boolean }) {
  return (
    <>
      {needsDateOrder && (
        <p className="error small" style={{ margin: 0 }}>
          The dates in this file don&apos;t show whether the day or the month comes first. Choose the date order to carry on.
        </p>
      )}
      <p className="notice small" style={{ margin: 0 }}>
        <strong>These go straight into your books.</strong> Each expense is booked as paid from Cash, in your company&apos;s own currency.
        Leave out any that are already in your opening balances, and staff claims still to be paid back.
      </p>
    </>
  );
}

// What will really be saved, so a misread date or amount shows before anything is booked
export const expenseCell = (key: string, text: string, dateFormat: string) => {
  if (!text) return text;
  if (key === 'date') return importDate(text, dateFormat) || `${text} (can't be read yet)`;
  if (key !== 'amount') return text;
  const amount = importAmount(text);
  return amount === null ? `${text} (can't be read)` : amount.toFixed(2);
};

export function RepeatChoice({ count, checked, disabled, onChange }: { count: number; checked: boolean; disabled: boolean; onChange: (on: boolean) => void }) {
  if (!count) return null;
  return (
    <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
      <input type="checkbox" checked={checked} disabled={disabled} onChange={(e) => onChange(e.target.checked)} />
      <span>
        Add the {count.toLocaleString()} already here as well. Only tick this if they are separate expenses that happen to have the same date,
        amount, description and category.
      </span>
    </label>
  );
}
