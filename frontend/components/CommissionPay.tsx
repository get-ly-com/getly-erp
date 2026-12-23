import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { hr, isoDate } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { plural } from '@/lib/format';
import useSubmit from '@/lib/useSubmit';

// Puts locked-in commission statements into a draft one-off pay run (migration 8905). The run is then approved and paid as usual.

export type Statement = {
  id: string;
  name: string;
  period_from: string;
  period_to: string;
  amount: number;
  status: 'payable' | 'paid';
  paid_on: string | null;
  carried: number | null;
  pay_run_id: string | null;
  pay_run_number: number | null;
  has_employee: boolean;
};

export const canGoToPayroll = (row: Statement) => row.status === 'payable' && !row.pay_run_id && Number(row.amount) > 0;

export default function CommissionPay({
  statements,
  currency,
  onClose,
}: {
  statements: Statement[];
  currency: string;
  onClose: () => void;
}) {
  const router = useRouter();
  const [chosen, setChosen] = useState(
    () => new Set(statements.filter((row) => row.has_employee).map((row) => row.id)),
  );
  const [date, setDate] = useState(isoDate(new Date()));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const total = statements.filter((row) => chosen.has(row.id)).reduce((sum, row) => sum + Number(row.amount), 0);

  const toggle = (id: string) =>
    setChosen((before) => {
      const next = new Set(before);
      if (!next.delete(id)) next.add(id);
      return next;
    });
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const made = await hr<{ run_id: string; run_number: number; people: number }>('commission_pay_run', {
          p_statements: [...chosen],
          p_pay_date: date,
        });
        toast.success(`Draft pay run ${made.run_number} created`, { detail: plural(made.people, 'person', 'people') });
        await router.push(`/dashboard/hr/payroll/${made.run_id}`);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Pay commission through payroll" onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">
          This makes a draft pay run. Check the tax on it, then approve and pay it as usual. Each statement is marked
          paid when the run is paid. If you change an amount on the run, the statement still shows its own amount.
        </p>
        <div className="table-wrap">
          <table>
            <thead>
              <tr>
                <th>Person</th>
                <th>Period</th>
                <th className="num">Amount</th>
              </tr>
            </thead>
            <tbody>
              {statements.map((row) => (
                <tr key={row.id}>
                  <td className="wrap">
                    <label className="check">
                      <input
                        type="checkbox"
                        disabled={!row.has_employee}
                        checked={chosen.has(row.id)}
                        onChange={() => toggle(row.id)}
                      />{' '}
                      {row.name}
                    </label>
                    {!row.has_employee && (
                      <div className="muted small">
                        Payroll cannot pay this person: no employee record is linked to their login, or they are a
                        contractor. Pay another way and mark it paid.
                      </div>
                    )}
                  </td>
                  <td>
                    {formatDate(row.period_from)} to {formatDate(row.period_to)}
                  </td>
                  <td className="num">{money(row.amount, currency)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <label>
          Pay date
          <input required type="date" value={date} onChange={(e) => setDate(e.target.value)} />
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || chosen.size === 0}>
            Create pay run for {money(total, currency)}
          </button>
          <button type="button" onClick={onClose}>
            Cancel
          </button>
        </div>
      </form>
    </Modal>
  );
}
