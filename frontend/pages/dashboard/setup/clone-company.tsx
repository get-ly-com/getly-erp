import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { currentTenantId, rpc } from '@/lib/db';
import { toast } from '@/components/Toast';

// Copy this company (migration 5350): open a new branch or a company in another country with the same setup:
// accounts, roles and permissions, products and prices, services, templates. No customers, stock or transactions.

export default function CloneCompany() {
  return <AppShell><CloneApp /></AppShell>;
}

type Preview = { name: string; currency: string; accounts: number; cost_centers: number; payment_terms: number; tax_rates: number; roles: number;
  items: number; services: number; email_templates: number; price_book: number; departments: number; company_limit: number | null; companies_owned: number };
type Result = { tenant_id: string; name: string; copied: Record<string, number | string>; notes: string[] };

const PARTS: { key: keyof Preview & string; label: string }[] = [
  { key: 'accounts', label: 'Chart of accounts' },
  { key: 'cost_centers', label: 'Branches and cost centres' },
  { key: 'payment_terms', label: 'Payment terms' },
  { key: 'tax_rates', label: 'Tax rates (same country only)' },
  { key: 'roles', label: 'Job roles, permissions and staff home screens' },
  { key: 'items', label: 'Products and selling prices (no stock)' },
  { key: 'services', label: 'Bookable services' },
  { key: 'email_templates', label: 'Email templates' },
  { key: 'price_book', label: 'Field price book' },
  { key: 'departments', label: 'Departments' }
];

function CloneApp() {
  const [p, setP] = useState<Preview | null>(null);
  const [error, setError] = useState('');
  const [name, setName] = useState('');
  const [country, setCountry] = useState('');
  const [currency, setCurrency] = useState('');
  const [parts, setParts] = useState<string[]>(PARTS.map((x) => x.key));
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState<Result | null>(null);

  const load = useCallback(async () => {
    try {
      const tenant = await currentTenantId();
      setP(await rpc<Preview>('core', 'clone_preview', { p_source: tenant }, false)); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const toggle = (k: string) => setParts(parts.includes(k) ? parts.filter((x) => x !== k) : [...parts, k]);
  const run = async () => {
    if (name.trim().length < 2) { toast.error('Give the new company a name'); return; }
    setBusy(true);
    try {
      const tenant = await currentTenantId();
      const r = await rpc<Result>('core', 'clone_company', {
        p_source: tenant, p_name: name.trim(), p_country: country.trim() || null, p_currency: currency.trim() || null, p_parts: parts
      }, false);
      setDone(r);
      toast.success(`${r.name} is ready`);
    } catch (err: any) { toast.error(err.message); }
    finally { setBusy(false); }
  };

  const head = (
    <div className="page-head"><div>
      <h1>Copy this company</h1>
      <p className="muted">Open a new branch or a company in another country with the same setup in one step. Customers, suppliers, staff, stock and transactions are not copied.</p>
    </div></div>
  );
  if (error) return <div className="stack">{head}<ErrorNotice title="This page didn’t load" message={error} onRetry={load} /></div>;
  if (!p) return <div className="stack">{head}<SkeletonText lines={6} /></div>;

  if (done) {
    return (
      <div className="stack">
        {head}
        <div className="card stack">
          <h3 style={{ margin: 0 }}>{done.name} is ready</h3>
          <ul>{Object.entries(done.copied).map(([k, v]) => <li key={k}>{PARTS.find((x) => x.key === k)?.label || k.replace(/_/g, ' ')}: {String(v)}</li>)}</ul>
          {done.notes.length > 0 && <div><strong>Check these</strong><ul>{done.notes.map((n) => <li key={n}>{n}</li>)}</ul></div>}
          <p className="muted">Switch to the new company from the company menu at the top to finish its setup and invite its team.</p>
        </div>
      </div>
    );
  }

  const full = p.company_limit !== null && p.companies_owned >= p.company_limit;
  return (
    <div className="stack">
      {head}
      <div className="card stack">
        <p>Copying from <strong>{p.name}</strong> ({p.currency})</p>
        <label>New company name<br /><input value={name} onChange={(e) => setName(e.target.value)} maxLength={120} style={{ width: 320 }} /></label>
        <div className="row" style={{ gap: 16, flexWrap: 'wrap' }}>
          <label>Country, if different<br />
            <input value={country} onChange={(e) => setCountry(e.target.value.toUpperCase().slice(0, 2))} placeholder="e.g. GB" style={{ width: 90 }} />
          </label>
          <label>Currency, if different<br />
            <input value={currency} onChange={(e) => setCurrency(e.target.value.toUpperCase().slice(0, 3))} placeholder="e.g. GBP" style={{ width: 90 }} />
          </label>
        </div>
        {country && <p className="muted">The new country’s tax pack and payroll rules are installed for you.</p>}
        <fieldset className="stack" style={{ border: 0, padding: 0 }}>
          <legend><strong>What to copy</strong></legend>
          {PARTS.map((x) => (
            <label key={x.key}><input type="checkbox" checked={parts.includes(x.key)} onChange={() => toggle(x.key)} /> {x.label} <span className="muted">({Number(p[x.key]) || 0})</span></label>
          ))}
        </fieldset>
        {full ? (
          <p className="text-danger">You own {p.companies_owned} companies, which is your limit. Ask ErpJoy support if you need more.</p>
        ) : (
          <div><button className="primary" disabled={busy} onClick={run}>{busy ? 'Copying…' : 'Create the new company'}</button></div>
        )}
      </div>
    </div>
  );
}
