import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { hr, isoDate } from '@/components/RetailKit';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

// Whether sales invoices earn commission for their salesperson, and when (migration 8905). Off until a company turns it on.

export type Basis = 'off' | 'paid' | 'sent';
export type InvoiceSetting = {
  now: Basis;
  since: string | null;
  next: { basis: Basis; from: string } | null;
  earliest: string | null;
};

const SHORT: Record<Basis, string> = {
  off: 'Invoices earn no commission',
  paid: 'Invoices earn commission as they are paid',
  sent: 'Invoices earn commission when they are sent',
};
const CHOICES: { value: Basis; label: string; help: string }[] = [
  {
    value: 'paid',
    label: 'When the customer pays',
    help: 'Each payment earns its share, and a refund takes its share back. Van sales and field jobs wait for payment too.',
  },
  {
    value: 'sent',
    label: 'When the invoice is sent',
    help: 'The whole invoice earns on its date, even if it is not paid yet. A later refund or write-off is taken off the next statement. Van sales and field jobs earn on their invoice date.',
  },
  {
    value: 'off',
    label: 'Never',
    help: 'Only shop, till, van, booking and field job sales earn. Van sales and field jobs earn on their invoice date.',
  },
];

export default function CommissionInvoices({
  setting,
  onSaved,
}: {
  setting: InvoiceSetting;
  onSaved: () => Promise<void>;
}) {
  const [open, setOpen] = useState(false);
  return (
    <section className="card section-head" aria-labelledby="commission-invoices">
      <div>
        <h2 id="commission-invoices" style={{ margin: 0 }}>
          {SHORT[setting.now]}
        </h2>
        <p className="muted" style={{ margin: '4px 0 0' }}>
          {setting.now === 'off'
            ? 'Turn this on to pay the salesperson chosen on each invoice.'
            : `For invoices dated from ${formatDate(setting.since)}.`}
          {setting.next && ` From ${formatDate(setting.next.from)}: ${SHORT[setting.next.basis].toLowerCase()}.`}
        </p>
      </div>
      <button onClick={() => setOpen(true)}>Change</button>
      {open && <Form setting={setting} onClose={() => setOpen(false)} onSaved={onSaved} />}
    </section>
  );
}

function Form({
  setting,
  onClose,
  onSaved,
}: {
  setting: InvoiceSetting;
  onClose: () => void;
  onSaved: () => Promise<void>;
}) {
  const now = new Date();
  const monthStart = isoDate(new Date(now.getFullYear(), now.getMonth(), 1));
  const earliest = setting.earliest || '';
  const [basis, setBasis] = useState<Basis>(setting.now === 'off' ? 'paid' : setting.now);
  const [from, setFrom] = useState(earliest > monthStart ? earliest : monthStart);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await hr('save_commission_invoices', { p_basis: basis, p_from: from });
        toast.success('Saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Commission on invoices" onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset style={{ border: 0, padding: 0, margin: '0 0 12px' }}>
          <legend>When does an invoice earn commission?</legend>
          {CHOICES.map(({ value, label, help }) => (
            <label key={value} className="check" style={{ alignItems: 'start', margin: '8px 0' }}>
              <input type="radio" name="basis" checked={basis === value} onChange={() => setBasis(value)} />
              <span>
                {label}
                <span className="muted small" style={{ display: 'block' }}>
                  {help}
                </span>
              </span>
            </label>
          ))}
        </fieldset>
        <label>
          For invoices dated from
          <input
            required
            type="date"
            min={earliest || undefined}
            value={from}
            onChange={(e) => setFrom(e.target.value)}
          />
        </label>
        {earliest && (
          <p className="muted small">
            Commission is locked in up to the day before {formatDate(earliest)}, so this can start then at the earliest.
          </p>
        )}
        <p className="muted small">
          Amounts are before tax. Foreign-currency invoices are converted to your own currency. An invoice made from a
          till order, van sale, booking or field job never pays its salesperson as well: the person who made that sale
          earns it.
        </p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>
            Save
          </button>
          <button type="button" onClick={onClose}>
            Cancel
          </button>
        </div>
      </form>
    </Modal>
  );
}
