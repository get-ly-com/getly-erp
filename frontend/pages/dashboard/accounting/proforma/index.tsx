import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, CreateMenu, FilterPills, PageHead, rowOpener, styles } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { INCOTERMS, PF_PILL, PF_STATUS, PF_TERMS, SHIPPING, lineNet, lineTax } from '@/lib/proforma';
import useSubmit from '@/lib/useSubmit';

// Proforma invoices: a priced offer the customer pays against before the real invoice exists.
// Nothing here posts to the ledger. "Convert to invoice" on the proforma creates the invoice.

export default function Proformas() {
  return <AppShell><ProformaApp /></AppShell>;
}

type Option = { id: string; name: string };
type Pf = {
  id: string; number: string; status: string; customer_id: string; customer_name: string; issue_date: string; valid_until: string;
  currency: string; total: number; advance_received: number; advance_due: number; payment_terms: string; incoterm: string | null;
  incoterm_place: string | null; invoice_id: string | null; invoice_number: string | null; quote_number: string | null;
  order_number: string | null; expiring_soon: boolean;
};
type Data = {
  can_edit: boolean; can_manage: boolean; base_currency: string; company: string;
  settings: { bank_details: string | null; payment_terms: string; incoterm: string | null; country_of_origin: string | null; validity_days: number; notes: string | null };
  stats: { total: number; by_status: Record<string, number>; open_value: { currency: string; total: number; count: number }[];
    advances_held: { currency: string; total: number }[]; expiring_7_days: number; converted_this_month: number; conversion_rate: number | null };
  proformas: Pf[]; customers: (Option & { email: string | null })[]; tax_rates: { id: string; name: string; rate: number; is_active: boolean }[];
  cash_accounts: Option[]; items: { id: string; sku: string | null; name: string; price: number | null; unit: string | null; hs_code: string | null }[];
  quotes: { id: string; number: string; status: string; total: number; name: string | null }[];
  orders: { id: string; number: string; total: number; currency: string; name: string }[];
};

const blankLine = { item_id: '', description: '', quantity: '1', unit_price: '', discount: '0', tax_rate_id: '', hs_code: '', origin: '' };
const plusDays = (days: number) => {
  const d = new Date(`${today()}T00:00:00`);
  d.setDate(d.getDate() + days);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};
const asText = (v: unknown) => (v === null || v === undefined ? '' : String(v));

type Filter = 'open' | 'all' | 'draft' | 'sent' | 'accepted' | 'paid' | 'converted' | 'expired' | 'cancelled';
const OPEN = ['draft', 'sent', 'accepted', 'paid'];

function ProformaApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [filter, setFilter] = useState<Filter>('open');
  const [q, setQ] = useState('');
  const [form, setForm] = useState<any>(null);
  const [source, setSource] = useState<null | 'quote' | 'order'>(null);
  const [settings, setSettings] = useState<any>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try { setData(await rpc<Data>('accounting', 'proforma_overview')); setError(''); } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  // ?edit=<id> opens the editor (from the proforma page), ?new=1 opens a blank one
  useEffect(() => {
    if (!data || !router.isReady) return;
    const edit = typeof router.query.edit === 'string' ? router.query.edit : '';
    if (edit) {
      rpc<any>('accounting', 'get_proforma', { p_id: edit }).then((pf) => setForm(toForm(pf))).catch((err) => setError(err.message));
      router.replace('/dashboard/accounting/proforma', undefined, { shallow: true });
    } else if (router.query.new) {
      openNew();
      router.replace('/dashboard/accounting/proforma', undefined, { shallow: true });
    }
  }, [data, router.isReady]);

  const toForm = (pf: any) => ({
    ...pf,
    advance_percent: asText(pf.advance_percent), due_days: asText(pf.due_days), terms_note: pf.terms_note || '',
    incoterm: pf.incoterm || '', incoterm_place: pf.incoterm_place || '', country_of_origin: pf.country_of_origin || '',
    port_of_loading: pf.port_of_loading || '', port_of_discharge: pf.port_of_discharge || '', shipping_method: pf.shipping_method || '',
    bank_details: pf.bank_details || '', notes: pf.notes || '',
    line_items: (pf.line_items || []).map((l: any) => ({
      item_id: l.item_id || '', description: l.description || '', quantity: asText(l.quantity), unit_price: asText(l.unit_price),
      discount: asText(l.discount ?? 0), tax_rate_id: l.tax_rate_id || '', hs_code: l.hs_code || '', origin: l.origin || ''
    }))
  });

  const openNew = () => {
    if (!data) return;
    const s = data.settings;
    setForm({
      customer_id: data.customers[0]?.id || '', issue_date: today(), valid_until: plusDays(s.validity_days || 30),
      currency: data.base_currency, payment_terms: s.payment_terms || 'advance_100', advance_percent: s.payment_terms === 'advance_part' ? '50' : '',
      terms_note: '', due_days: '0', incoterm: s.incoterm || '', incoterm_place: '', country_of_origin: s.country_of_origin || '',
      port_of_loading: '', port_of_discharge: '', shipping_method: '', bank_details: s.bank_details || '', notes: s.notes || '',
      line_items: [blankLine]
    });
  };

  const rows = useMemo(() => {
    if (!data) return [];
    const term = q.trim().toLowerCase();
    return data.proformas.filter((p) => (filter === 'all' ? true : filter === 'open' ? OPEN.includes(p.status) : p.status === filter)
      && (!term || [p.number, p.customer_name, p.quote_number, p.order_number, p.invoice_number].some((v) => (v || '').toLowerCase().includes(term))));
  }, [data, filter, q]);

  if (!data) {
    return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Proforma invoices didn’t load" message={error} onRetry={() => { load(); }} /> : <SkeletonTable rows={5} columns={6} />}</div>;
  }

  const st = data.stats;
  const count = (s: string) => st.by_status[s] || 0;
  const openCount = OPEN.reduce((n, s) => n + count(s), 0);
  const awaitingConversion = data.proformas.filter((p) => p.status === 'paid');
  const expiring = data.proformas.filter((p) => p.expiring_soon);

  const fromSource = (id: string) => run(async () => {
    try {
      const newId = await rpc<string>('accounting', source === 'quote' ? 'create_proforma_from_quote' : 'create_proforma_from_order',
        source === 'quote' ? { p_quote: id } : { p_order: id });
      toast.success('Proforma drafted', { detail: 'Check the terms and shipping details, then send it.' });
      setSource(null);
      router.push(`/dashboard/accounting/proforma/${newId}`);
    } catch (err: any) { setError(err.message); }
  });

  const saveSettings = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('accounting', 'save_proforma_settings', { p_data: settings });
        toast.success('Defaults saved', { detail: 'New proformas start with these.' });
        setSettings(null);
        await load();
      } catch (err: any) { setError(err.message); }
    });
  };

  const menu = [
    { label: 'From a quote', icon: 'quote', hint: `${data.quotes.length} open`, onClick: () => setSource('quote') },
    { label: 'From a sales order', icon: 'deal', hint: `${data.orders.length} open`, onClick: () => setSource('order') },
    ...(data.can_manage ? [{ label: 'Defaults', icon: 'settings', hint: 'Bank details, terms', onClick: () => setSettings({ ...data.settings, bank_details: data.settings.bank_details || '', country_of_origin: data.settings.country_of_origin || '', incoterm: data.settings.incoterm || '', notes: data.settings.notes || '', validity_days: String(data.settings.validity_days) }) }] : [])
  ];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Proforma invoices" line="Price an order for the customer to pay against before you invoice. A proforma never posts to the ledger. Convert it to a real invoice when it is time to bill.">
        {data.can_edit && <CreateMenu label="New proforma" onClick={openNew} items={menu} />}
      </PageHead>

      <ErrorNotice message={error} onRetry={() => { load(); }} />

      <div className="stats">
        <div className="card">
          <div className="stat-label">Open</div>
          <div className="stat-value">{openCount}</div>
          <div className="muted">{st.open_value.length ? st.open_value.map((v) => money(v.total, v.currency)).join(' · ') : 'Nothing open'}</div>
        </div>
        <div className="card">
          <div className="stat-label">Advances held</div>
          <div className="stat-value">{st.advances_held.length ? st.advances_held.map((v) => money(v.total, v.currency)).join(' · ') : money(0, data.base_currency)}</div>
          <div className="muted">Received, not yet on an invoice</div>
        </div>
        <div className="card">
          <div className="stat-label">Expiring in 7 days</div>
          <div className="stat-value">{st.expiring_7_days}</div>
          <div className="muted">{count('expired')} expired</div>
        </div>
        <div className="card">
          <div className="stat-label">Invoiced this month</div>
          <div className="stat-value">{st.converted_this_month}</div>
          <div className="muted">{st.conversion_rate === null ? 'No closed proformas yet' : `${st.conversion_rate}% of closed proformas became invoices`}</div>
        </div>
      </div>

      {(awaitingConversion.length > 0 || expiring.length > 0) && (
        <div className={`card ${styles.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {awaitingConversion.length > 0 && <li>{awaitingConversion.length} proforma{awaitingConversion.length === 1 ? ' has' : 's have'} an advance received but no invoice yet. The money reaches the books when you convert. <button type="button" className="link" onClick={() => setFilter('paid')}>Show them</button></li>}
            {expiring.length > 0 && <li>{expiring.length} proforma{expiring.length === 1 ? '' : 's'} expire{expiring.length === 1 ? 's' : ''} within 7 days. Follow up or extend the valid until date.</li>}
          </ul>
        </div>
      )}

      <div className="card table-wrap">
        <div className="report-filters">
          <FilterPills<Filter> label="Show" value={filter} onChange={setFilter} options={[
            { id: 'open', label: 'Open', count: openCount },
            { id: 'draft', label: 'Draft', count: count('draft') },
            { id: 'sent', label: 'Sent', count: count('sent') },
            { id: 'accepted', label: 'Accepted', count: count('accepted') },
            { id: 'paid', label: 'Advance received', count: count('paid') },
            { id: 'converted', label: 'Invoiced', count: count('converted') },
            { id: 'expired', label: 'Expired', count: count('expired') },
            { id: 'cancelled', label: 'Cancelled', count: count('cancelled') },
            { id: 'all', label: 'All', count: st.total }
          ]} />
          <label>Search<input type="search" placeholder="Number, customer, quote or invoice" value={q} onChange={(e) => setQ(e.target.value)} /></label>
        </div>
        {rows.length === 0 ? (
          <EmptyState compact icon="invoice" title={st.total ? 'Nothing matches' : 'No proforma invoices yet'}
            line={st.total ? 'Try another filter.' : 'Create one for an export order or any customer who pays in advance. You can start from a quote or a sales order.'} />
        ) : (
          <table className={styles.collapse}>
            <thead><tr><th>Proforma</th><th>Customer</th><th className={styles.lo}>Valid until</th><th className={styles.lo}>Terms</th>
              <th className="num">Total</th><th className={`num ${styles.lo}`}>Advance</th><th>Status</th></tr></thead>
            <tbody>
              {rows.map((p) => (
                <tr key={p.id} {...rowOpener(() => router.push(`/dashboard/accounting/proforma/${p.id}`))}>
                  <td><Link href={`/dashboard/accounting/proforma/${p.id}`}><strong>{p.number}</strong></Link>
                    <div className="muted">{formatDate(p.issue_date)}{p.quote_number ? ` · ${p.quote_number}` : ''}{p.order_number ? ` · ${p.order_number}` : ''}</div></td>
                  <td className="wrap">{p.customer_name}{p.incoterm && <div className="muted">{p.incoterm} {p.incoterm_place}</div>}</td>
                  <td className={styles.lo}>{formatDate(p.valid_until)}{p.expiring_soon && <div className="late">Expires soon</div>}</td>
                  <td className={`wrap ${styles.lo}`}>{PF_TERMS.find((t) => t.id === p.payment_terms)?.label}</td>
                  <td className="num"><Amount value={p.total} currency={p.currency} /></td>
                  <td className={`num ${styles.lo}`}><Amount value={p.advance_received} currency={p.currency} blankZero /></td>
                  <td><span className={`badge ${PF_PILL[p.status] || ''}`}>{PF_STATUS[p.status] || p.status}</span>
                    {p.invoice_number && <div className="muted">{p.invoice_number}</div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </div>

      {form && <ProformaForm data={data} initial={form} onClose={() => setForm(null)} onSaved={(id) => { setForm(null); router.push(`/dashboard/accounting/proforma/${id}`); }} />}

      {source && (
        <Modal title={source === 'quote' ? 'Proforma from a quote' : 'Proforma from a sales order'} onClose={() => setSource(null)}>
          {(source === 'quote' ? data.quotes : data.orders).length === 0 ? (
            <p className="muted">{source === 'quote' ? 'No open quotes with lines and a contact or company. Make one in CRM, Quotes.' : 'No open sales orders without an invoice. Make one in Revenue, Orders.'}</p>
          ) : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>{source === 'quote' ? 'Quote' : 'Order'}</th><th>Customer</th><th className="num">Total</th><th /></tr></thead>
                <tbody>
                  {source === 'quote'
                    ? data.quotes.map((x) => (
                      <tr key={x.id}><td>{x.number} <span className="muted">{x.status}</span></td><td className="wrap">{x.name}</td>
                        <td className="num"><Amount value={x.total} currency={data.base_currency} /></td>
                        <td className="num"><button type="button" className="small" disabled={busy} onClick={() => fromSource(x.id)}>Use</button></td></tr>
                    ))
                    : data.orders.map((x) => (
                      <tr key={x.id}><td>{x.number}</td><td className="wrap">{x.name}</td>
                        <td className="num"><Amount value={x.total} currency={x.currency} /></td>
                        <td className="num"><button type="button" className="small" disabled={busy} onClick={() => fromSource(x.id)}>Use</button></td></tr>
                    ))}
                </tbody>
              </table>
            </div>
          )}
          <p className="muted">The lines, prices, discounts and tax are copied. The quote or order is linked, so it gets the invoice when you convert.</p>
          <div className="form-actions"><button type="button" onClick={() => setSource(null)}>Close</button></div>
        </Modal>
      )}

      {settings && (
        <Modal title="Proforma defaults" onClose={() => setSettings(null)}>
          <form onSubmit={saveSettings}>
            <div className="form-grid">
              <label>Payment terms
                <select value={settings.payment_terms} onChange={(e) => setSettings({ ...settings, payment_terms: e.target.value })}>
                  {PF_TERMS.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
                </select>
              </label>
              <label>Incoterm
                <select value={settings.incoterm} onChange={(e) => setSettings({ ...settings, incoterm: e.target.value })}>
                  <option value="">None</option>
                  {INCOTERMS.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
                </select>
              </label>
              <label>Country of origin<input maxLength={60} value={settings.country_of_origin} onChange={(e) => setSettings({ ...settings, country_of_origin: e.target.value })} /></label>
              <label>Valid for (days)<input required type="number" min="1" max="365" value={settings.validity_days} onChange={(e) => setSettings({ ...settings, validity_days: e.target.value })} /></label>
            </div>
            <label style={{ marginTop: 12 }}>Bank details for payment<textarea rows={4} maxLength={2000} placeholder="Bank name, account name, IBAN or account number, SWIFT or BIC" value={settings.bank_details} onChange={(e) => setSettings({ ...settings, bank_details: e.target.value })} /></label>
            <label style={{ marginTop: 12 }}>Notes on every proforma<textarea rows={2} maxLength={2000} value={settings.notes} onChange={(e) => setSettings({ ...settings, notes: e.target.value })} /></label>
            <div className="form-actions">
              <button className="primary" disabled={busy}>Save</button>
              <button type="button" onClick={() => setSettings(null)}>Cancel</button>
            </div>
          </form>
        </Modal>
      )}
    </div>
  );
}

function ProformaForm({ data, initial, onClose, onSaved }: { data: Data; initial: any; onClose: () => void; onSaved: (id: string) => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (field: string, value: unknown) => setForm((current: any) => ({ ...current, [field]: value }));
  const setLine = (index: number, changes: any) =>
    set('line_items', form.line_items.map((line: any, i: number) => (i === index ? { ...line, ...changes } : line)));
  const chooseItem = (index: number, id: string) => {
    const item = data.items.find((row) => row.id === id);
    setLine(index, item ? { item_id: id, description: item.name, unit_price: asText(item.price), hs_code: item.hs_code || '' } : { item_id: '' });
  };

  const rateOf = (id: string) => Number(data.tax_rates.find((t) => t.id === id)?.rate || 0);
  const subtotal = form.line_items.reduce((sum: number, line: any) => sum + lineNet(line), 0);
  const tax = form.line_items.reduce((sum: number, line: any) => sum + lineTax(line, rateOf(line.tax_rate_id)), 0);
  const currency = (form.currency || data.base_currency).toUpperCase();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const id = await rpc<string>('accounting', 'save_proforma', { p_data: form });
        toast.success(form.id ? `${form.number} saved` : 'Proforma created', { detail: 'Nothing has been posted to the ledger.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${form.number}` : 'New proforma invoice'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Customer
            <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Choose</option>
              {data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Proforma date<input required type="date" value={form.issue_date} onChange={(e) => set('issue_date', e.target.value)} /></label>
          <label>Valid until<input required type="date" min={form.issue_date} value={form.valid_until} onChange={(e) => set('valid_until', e.target.value)} /></label>
          <label>Currency<input required maxLength={3} pattern="[A-Za-z]{3}" value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
        </div>
        {data.customers.length === 0 && <p className="muted">Add a customer under Accounting, Customers first.</p>}

        <h3>Lines</h3>
        <div className="lines">
          {form.line_items.map((line: any, index: number) => (
            <div key={index}>
              <div className="quote-line">
                <select aria-label="Product" value={line.item_id || ''} onChange={(e) => chooseItem(index, e.target.value)}>
                  <option value="">Custom line</option>
                  {data.items.map((item) => <option key={item.id} value={item.id}>{item.sku} {item.name}</option>)}
                </select>
                <input required aria-label="Description" placeholder="Description" value={line.description} onChange={(e) => setLine(index, { description: e.target.value })} />
                <input required aria-label="Quantity" type="number" min={line.item_id ? '1' : '0.01'} step={line.item_id ? '1' : '0.01'} value={line.quantity} onChange={(e) => setLine(index, { quantity: e.target.value })} />
                <input required aria-label="Unit price" placeholder="Price" type="number" min="0" step="0.01" value={line.unit_price} onChange={(e) => setLine(index, { unit_price: e.target.value })} />
                <input aria-label="Discount percent" placeholder="%" type="number" min="0" max="100" step="0.01" value={line.discount} onChange={(e) => setLine(index, { discount: e.target.value })} />
                <select aria-label="Tax" value={line.tax_rate_id || ''} onChange={(e) => setLine(index, { tax_rate_id: e.target.value })}>
                  <option value="">No tax</option>
                  {data.tax_rates.filter((t) => t.is_active || t.id === line.tax_rate_id).map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                </select>
                <button type="button" aria-label={`Remove line ${index + 1}`} disabled={form.line_items.length === 1} onClick={() => set('line_items', form.line_items.filter((_: any, i: number) => i !== index))}>×</button>
              </div>
              <div className="row-actions" style={{ marginTop: 4 }}>
                <input aria-label={`HS code, line ${index + 1}`} placeholder="HS code" maxLength={20} style={{ maxWidth: 140 }} value={line.hs_code} onChange={(e) => setLine(index, { hs_code: e.target.value })} />
                <input aria-label={`Country of origin, line ${index + 1}`} placeholder="Origin, if different" maxLength={60} style={{ maxWidth: 200 }} value={line.origin} onChange={(e) => setLine(index, { origin: e.target.value })} />
                <span className="muted num">{money(lineNet(line), currency)}</span>
              </div>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => set('line_items', [...form.line_items, blankLine])}>Add line</button>
        <p aria-live="polite" className="num">Subtotal {money(subtotal, currency)} · Tax {money(tax, currency)} · Total <strong>{money(subtotal + tax, currency)}</strong></p>

        <h3>Payment</h3>
        <div className="form-grid">
          <label>Payment terms
            <select value={form.payment_terms} onChange={(e) => set('payment_terms', e.target.value)}>
              {PF_TERMS.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
            </select>
          </label>
          {form.payment_terms === 'advance_part' && (
            <label>Advance (%)<input required type="number" min="1" max="100" step="0.01" value={form.advance_percent} onChange={(e) => set('advance_percent', e.target.value)} /></label>
          )}
          <label>Invoice due after (days)<input type="number" min="0" max="365" value={form.due_days} onChange={(e) => set('due_days', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 12 }}>{form.payment_terms === 'other' ? 'Payment terms' : 'More about the terms'}
          <input required={form.payment_terms === 'other'} maxLength={1000} placeholder={form.payment_terms.startsWith('lc') ? 'LC number, issuing bank, latest shipment date' : 'Optional'} value={form.terms_note} onChange={(e) => set('terms_note', e.target.value)} />
        </label>
        <label style={{ marginTop: 12 }}>Bank details for payment<textarea rows={3} maxLength={2000} placeholder="Bank name, account name, IBAN or account number, SWIFT or BIC" value={form.bank_details} onChange={(e) => set('bank_details', e.target.value)} /></label>

        <h3>Shipping and export</h3>
        <div className="form-grid">
          <label>Incoterm
            <select value={form.incoterm} onChange={(e) => set('incoterm', e.target.value)}>
              <option value="">None</option>
              {INCOTERMS.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
            </select>
          </label>
          {form.incoterm && <label>Named place<input required maxLength={120} placeholder="Port or town" value={form.incoterm_place} onChange={(e) => set('incoterm_place', e.target.value)} /></label>}
          <label>Country of origin<input maxLength={60} value={form.country_of_origin} onChange={(e) => set('country_of_origin', e.target.value)} /></label>
          <label>Ships by
            <select value={form.shipping_method} onChange={(e) => set('shipping_method', e.target.value)}>
              <option value="">Not set</option>
              {SHIPPING.map((t) => <option key={t.id} value={t.id}>{t.label}</option>)}
            </select>
          </label>
          <label>Port of loading<input maxLength={120} value={form.port_of_loading} onChange={(e) => set('port_of_loading', e.target.value)} /></label>
          <label>Port of discharge<input maxLength={120} value={form.port_of_discharge} onChange={(e) => set('port_of_discharge', e.target.value)} /></label>
        </div>
        <label style={{ marginTop: 12 }}>Notes for the customer<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>

        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
