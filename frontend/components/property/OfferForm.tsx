import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { PersonField, crm, styles as s, usePeople } from '@/components/property/kit';
import { FINANCE } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function OfferForm({
  listingId,
  currency,
  onSaved,
  onCancel,
}: {
  listingId: string;
  currency: string;
  onSaved: () => void;
  onCancel: () => void;
}) {
  const people = usePeople();
  const [f, setF] = useState({ contact_id: '', amount: '', finance: 'unknown', good_until: '', conditions: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await crm('add_property_offer', { p_data: { ...f, listing_id: listingId } });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <form onSubmit={save}>
      <div className="form-grid">
        <PersonField
          label="Buyer"
          required
          value={f.contact_id}
          onChange={(v) => setF({ ...f, contact_id: v })}
          people={people}
        />
        <label>
          Offer ({currency})
          <input
            type="number"
            min={0.01}
            step="any"
            required
            value={f.amount}
            onChange={(e) => setF({ ...f, amount: e.target.value })}
          />
        </label>
        <label>
          Paying by
          <select value={f.finance} onChange={(e) => setF({ ...f, finance: e.target.value })}>
            {Object.entries(FINANCE).map(([k, v]) => (
              <option key={k} value={k}>
                {v}
              </option>
            ))}
          </select>
        </label>
        <label>
          Good until
          <input type="date" value={f.good_until} onChange={(e) => setF({ ...f, good_until: e.target.value })} />
        </label>
        <label className={s.wide}>
          Conditions
          <textarea
            rows={2}
            maxLength={2000}
            value={f.conditions}
            onChange={(e) => setF({ ...f, conditions: e.target.value })}
            placeholder="Subject to survey, furniture included"
          />
        </label>
      </div>
      {error && <ErrorNotice message={error} />}
      <div className="form-actions">
        <button type="button" onClick={onCancel}>
          Cancel
        </button>
        <button className="primary" disabled={busy}>
          {busy ? 'Saving…' : 'Save offer'}
        </button>
      </div>
    </form>
  );
}
