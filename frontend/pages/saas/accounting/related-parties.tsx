import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function RelatedParties() {
  return <AppShell><RelatedPartiesApp /></AppShell>;
}

type Option = { id: string; name: string };
type Party = { id: string; name: string; relationship: string; notes: string | null;
  customer_id: string | null; customer_name: string | null; vendor_id: string | null; vendor_name: string | null;
  employee_id: string | null; employee_name: string | null;
  sales: number; purchases: number; receivable: number; payable: number; compensation: number | null };
type Report = { currency: string; parties: Party[];
  totals: { sales: number; purchases: number; receivable: number; payable: number; key_management_compensation: number };
  customers: Option[]; vendors: Option[]; employees: Option[] };
type Form = { id: string | null; name: string; relationship: string; customer: string; vendor: string; employee: string; notes: string };

const RELATIONSHIP: Record<string, string> = {
  parent: 'Parent', subsidiary: 'Subsidiary', associate: 'Associate or joint venture', key_management: 'Key management personnel',
  close_family: 'Close family of key management', kmp_controlled: 'Entity controlled by key management', other: 'Other'
};
const blank: Form = { id: null, name: '', relationship: 'parent', customer: '', vendor: '', employee: '', notes: '' };

function RelatedPartiesApp() {
  const [from, setFrom] = useState(`${today().slice(0, 4)}-01-01`);
  const [to, setTo] = useState(today());
  const [data, setData] = useState<Report | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Report>('accounting', 'related_party_report', { p_from: from, p_to: to }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => { load(); }, [from, to]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!form) return;
    return run(async () => {
      try {
        await rpc('accounting', 'save_related_party', {
          p_party: form.id, p_name: form.name, p_relationship: form.relationship, p_customer: form.customer || null,
          p_vendor: form.vendor || null, p_employee: form.employee || null, p_notes: form.notes
        });
        toast.success('Related party saved');
        setForm(null);
        await load();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const remove = (p: Party) => run(async () => {
    if (!window.confirm(`Remove ${p.name} from the register?`)) return;
    try {
      await rpc('accounting', 'delete_related_party', { p_party: p.id });
      toast.success('Removed');
      await load();
    } catch (err: any) {
      setError(err.message);
    }
  });

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Could not load this page" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={4} columns={6} />}</div>;
  }

  const edit = (p: Party) => setForm({ id: p.id, name: p.name, relationship: p.relationship, customer: p.customer_id || '',
    vendor: p.vendor_id || '', employee: p.employee_id || '', notes: p.notes || '' });
  const pick = (label: string, value: string, options: Option[], set: (v: string) => void) => (
    <label>{label}
      <select value={value} onChange={(e) => set(e.target.value)}>
        <option value="">None</option>
        {options.map((o) => <option key={o.id} value={o.id}>{o.name}</option>)}
      </select>
    </label>
  );

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Related parties" line="IAS 24: list related parties and link them to customers, vendors or an employee. The disclosure shows sales, purchases and balances owed at the period end.">
        <button className="primary" onClick={() => setForm(blank)}>Add related party</button>
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      <div className="card">
        <div className="report-filters">
          <label>From<input type="date" value={from} onChange={(e) => setFrom(e.target.value)} /></label>
          <label>To<input type="date" value={to} onChange={(e) => setTo(e.target.value)} /></label>
        </div>
        <p>Sales <strong>{money(data.totals.sales)}</strong> · purchases <strong>{money(data.totals.purchases)}</strong> · receivable <strong>{money(data.totals.receivable)}</strong> · payable <strong>{money(data.totals.payable)}</strong> · key management compensation <strong>{money(data.totals.key_management_compensation)}</strong></p>
        <p className="muted">Compensation is estimated from each linked employee's current pay rate for the days in the period.</p>
      </div>

      {form && (
        <form className="card" onSubmit={save}>
          <h2>{form.id ? 'Edit related party' : 'Add a related party'}</h2>
          <div className="form-grid">
            <label>Name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Relationship
              <select value={form.relationship} onChange={(e) => setForm({ ...form, relationship: e.target.value })}>
                {Object.entries(RELATIONSHIP).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
              </select>
            </label>
            {pick('Customer record', form.customer, data.customers, (v) => setForm({ ...form, customer: v }))}
            {pick('Vendor record', form.vendor, data.vendors, (v) => setForm({ ...form, vendor: v }))}
            {pick('Employee (for compensation)', form.employee, data.employees, (v) => setForm({ ...form, employee: v }))}
            <label>Notes<input maxLength={500} value={form.notes} onChange={(e) => setForm({ ...form, notes: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" className="ghost" onClick={() => setForm(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save</button>
          </div>
        </form>
      )}

      {data.parties.length === 0 ? (
        <div className="card">
          <EmptyState icon="item" title="No related parties yet" line="Add your parent, subsidiaries, associates, directors and their families, and link their customer or vendor records."
            action={{ label: 'Add related party', onClick: () => setForm(blank) }} />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr><th>Related party</th><th>Linked to</th><th className="num">Sales</th><th className="num">Purchases</th>
                <th className="num">Receivable</th><th className="num">Payable</th><th className="num">Compensation</th><th /></tr>
            </thead>
            <tbody>
              {data.parties.map((p) => (
                <tr key={p.id}>
                  <td><strong>{p.name}</strong> <span className="muted">{RELATIONSHIP[p.relationship]}</span>{p.notes && <div className="muted">{p.notes}</div>}</td>
                  <td className="muted">{[p.customer_name && `Customer: ${p.customer_name}`, p.vendor_name && `Vendor: ${p.vendor_name}`,
                    p.employee_name && `Employee: ${p.employee_name}`].filter(Boolean).map((s) => <div key={s as string}>{s}</div>)}</td>
                  <td className="num">{money(p.sales)}</td>
                  <td className="num">{money(p.purchases)}</td>
                  <td className="num">{money(p.receivable)}</td>
                  <td className="num">{money(p.payable)}</td>
                  <td className="num">{p.compensation === null ? '—' : money(p.compensation)}</td>
                  <td className="num">
                    <button type="button" className="ghost small" onClick={() => edit(p)}>Edit</button>
                    <button type="button" className="ghost small" onClick={() => remove(p)}>Remove</button>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}
