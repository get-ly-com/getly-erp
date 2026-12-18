import { FormEvent, useEffect, useState } from 'react';
import { useRouter } from 'next/router';
import { PublicShell } from '@/components/PublicPage';
import { getSupabase } from '@/lib/supabase';

// Public supplier registration (8630). The supplier fills in their own company, tax, bank and insurance
// details. The form lands on the company's supplier onboarding checklist, where staff check each step.

type Info = { company: string; invited: boolean; name: string | null; email: string | null; decided: boolean; sent_at: string | null };
type Form = Record<string, string | boolean>;

// Anonymous visitors can only call functions in the public schema (8631).
const call = async <T,>(name: string, args: Record<string, unknown>): Promise<T> => {
  const { data, error } = await getSupabase().rpc(name, args);
  if (error) throw new Error(error.message || 'That didn’t work. Please try again.');
  return data as T;
};

const FIELDS: { key: string; label: string; required?: boolean; type?: string; wide?: boolean; hint?: string }[] = [
  { key: 'legal_name', label: 'Legal company name', required: true },
  { key: 'trading_name', label: 'Trading name, if different' },
  { key: 'registration_number', label: 'Company registration number' },
  { key: 'tax_number', label: 'VAT or tax number' },
  { key: 'address', label: 'Registered address', required: true, wide: true },
  { key: 'country', label: 'Country' },
  { key: 'website', label: 'Website' },
  { key: 'contact_name', label: 'Contact name', required: true },
  { key: 'email', label: 'Contact email', required: true, type: 'email' },
  { key: 'phone', label: 'Phone' },
];
const BANK: typeof FIELDS = [
  { key: 'bank_name', label: 'Bank name' },
  { key: 'account_name', label: 'Account holder name' },
  { key: 'account_number', label: 'Account number or IBAN', required: true },
  { key: 'bank_code', label: 'SWIFT, sort code or routing number' },
];
const MORE: typeof FIELDS = [
  { key: 'payment_terms', label: 'Your usual payment terms', hint: 'For example 30 days' },
  { key: 'insurer', label: 'Insurer' },
  { key: 'insurance_expiry', label: 'Insurance expiry', type: 'date' },
];

export default function SupplierSignup() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [data, setData] = useState<Info | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    if (!token) return;
    call<Info>('supplier_signup_info', { p_token: token }).then(setData, (err) => setError(err.message));
  }, [token]);
  const [form, setForm] = useState<Form>({});
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState('');
  const [done, setDone] = useState(false);

  useEffect(() => {
    if (data) setForm((f) => ({ legal_name: data.name || '', email: data.email || '', ...f }));
  }, [data]);

  const set = (key: string, value: string | boolean) => setForm((f) => ({ ...f, [key]: value }));
  const field = (f: (typeof FIELDS)[number]) => (
    <label key={f.key} style={f.wide ? { gridColumn: '1 / -1' } : undefined}>
      {f.label}{f.required && ' *'}
      {f.wide
        ? <textarea rows={3} required={f.required} maxLength={1000} value={String(form[f.key] ?? '')} onChange={(e) => set(f.key, e.target.value)} />
        : <input type={f.type || 'text'} required={f.required} maxLength={200} placeholder={f.hint}
            value={String(form[f.key] ?? '')} onChange={(e) => set(f.key, e.target.value)} />}
    </label>
  );

  const submit = async (e: FormEvent) => {
    e.preventDefault();
    setBusy(true); setNote('');
    try { await call('supplier_signup_submit', { p_token: token, p_data: form }); setDone(true); window.scrollTo(0, 0); }
    catch (err: any) { setNote(err.message); }
    finally { setBusy(false); }
  };

  return (
    <PublicShell title={data ? `Become a supplier to ${data.company}` : 'Supplier registration'} error={error} loading={!data}>
      {data && (done ? (
        <div className="card">
          <h1>Thank you</h1>
          <p>{data.company} has your details. They will check them, including calling you to confirm your bank details, before
            approving you as a supplier.</p>
          {data.invited && <p className="muted small">You can use this link again to correct anything until they have checked your bank details.</p>}
        </div>
      ) : data.decided ? (
        <div className="card"><h1>Already decided</h1><p className="muted">Your application to {data.company} has been decided. Contact them directly.</p></div>
      ) : (
        <form className="stack" onSubmit={submit}>
          <header>
            <p className="muted small">{data.company}</p>
            <h1>Supplier registration</h1>
            <p className="muted small">Fill in your company details so {data.company} can set you up as a supplier. Fields marked * are needed.
              {data.sent_at && ` You sent this form on ${new Date(data.sent_at).toLocaleDateString()}; sending it again replaces it.`}</p>
          </header>
          <section className="card stack">
            <h2>Your company</h2>
            <div className="form-grid">{FIELDS.map(field)}</div>
          </section>
          <section className="card stack">
            <h2>Where to pay you</h2>
            <p className="muted small">{data.company} will call you on a number they already have to confirm these before paying.
              They will never ask you to change bank details by email.</p>
            <div className="form-grid">{BANK.map(field)}</div>
          </section>
          <section className="card stack">
            <h2>Terms and insurance</h2>
            <div className="form-grid">{MORE.map(field)}</div>
            <label className="row" style={{ gap: 8 }}>
              <input type="checkbox" checked={!!form.handles_data} onChange={(e) => set('handles_data', e.target.checked)} />
              We will see or hold {data.company}’s customer or staff data
            </label>
            <label>Anything else<textarea rows={3} maxLength={1000} value={String(form.notes ?? '')} onChange={(e) => set('notes', e.target.value)} /></label>
          </section>
          <label className="row" style={{ gap: 8 }}>
            <input type="checkbox" required checked={!!form.confirm} onChange={(e) => set('confirm', e.target.checked)} />
            These details are correct and I can give them on behalf of the company
          </label>
          {note && <p className="small" role="alert">{note}</p>}
          <div><button className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send'}</button></div>
        </form>
      ))}
    </PublicShell>
  );
}
