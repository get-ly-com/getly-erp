import Link from 'next/link';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { Amount, PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { celebrate } from '@/components/Celebrate';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, isUuid, today } from '@/lib/api';
import { downloadCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import { categoryName } from '@/lib/einvoice';
import useSubmit from '@/lib/useSubmit';
import e from '@/styles/einvoice.module.css';
import k from '@/styles/accounting.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// VAT returns worked out from the ledger. Sales tax by address (US-style) is not covered here.

export default function TaxReturns() {
  return <AppShell><TaxReturnsApp /></AppShell>;
}

type Box = { box: string; label: string; amount?: number | null; adjustment?: number | null; vat: number; side?: 'sales' | 'purchases'; kind: 'line' | 'total' | 'result' | 'input' };
type Line = { source_type: 'invoice' | 'credit_note' | 'bill'; source_id: string; number: string; doc_date: string; entry_date: string; party: string | null; side: string; category: string; net: number; vat: number; adjustment: boolean; box: string | null };
type Figures = {
  layout: 'ksa_vat' | 'generic'; from: string; to: string; currency: string; base_currency: string; factor: number; needs_rate: boolean;
  boxes: Box[]; lines: Line[]; out_of_scope: { sales: number; purchases: number } | number;
  ledger: { sales_vat: number; purchase_vat: number; other: number; boxes_sales_vat: number; boxes_purchase_vat: number; difference: number };
};
type Return = {
  id: string; layout: 'ksa_vat' | 'generic'; period_from: string; period_to: string; status: 'draft' | 'filed';
  corrections: number; credit_carried: number; notes: string | null; filed_on: string | null; filed_reference: string | null;
  figures: Figures; changed_since_filing: number | null; lock_date: string | null;
};
type Overview = {
  base_currency: string; lock_date: string | null; ksa: boolean;
  settings: { untaxed_sales: string; untaxed_purchases: string; sar_rate: number | null } | null;
  returns: { id: string; layout: string; period_from: string; period_to: string; status: string; filed_on: string | null; filed_reference: string | null; net: number | null; currency: string | null }[];
  rates: { id: string; name: string; rate: number; category: string | null }[];
};

const LAYOUTS: Record<string, string> = { ksa_vat: 'Saudi VAT return (ZATCA)', generic: 'VAT or GST return' };
const KIND: Record<string, string> = { invoice: 'Invoice', credit_note: 'Credit note', bill: 'Bill' };
const iso = (d: Date) => d.toISOString().slice(0, 10);

function lastPeriods(): { label: string; from: string; to: string }[] {
  const now = new Date();
  const y = now.getUTCFullYear();
  const m = now.getUTCMonth();
  const month = (offset: number) => [new Date(Date.UTC(y, m + offset, 1)), new Date(Date.UTC(y, m + offset + 1, 0))];
  const q = Math.floor(m / 3);
  const quarter = (offset: number) => [new Date(Date.UTC(y, (q + offset) * 3, 1)), new Date(Date.UTC(y, (q + offset) * 3 + 3, 0))];
  const [lm1, lm2] = month(-1);
  const [lq1, lq2] = quarter(-1);
  const [tq1, tq2] = quarter(0);
  return [
    { label: `Last month (${lm1.toLocaleString('en', { month: 'short', timeZone: 'UTC' })})`, from: iso(lm1), to: iso(lm2) },
    { label: 'Last quarter', from: iso(lq1), to: iso(lq2) },
    { label: 'This quarter so far', from: iso(tq1), to: iso(tq2) }
  ];
}

function TaxReturnsApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const id = typeof router.query.id === 'string' && isUuid(router.query.id) ? router.query.id : null;

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('einvoice', 'tax_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const openReturn = (rid: string | null) => router.push(rid ? { pathname: router.pathname, query: { id: rid } } : { pathname: router.pathname }, undefined, { shallow: true });

  const head = (
    <PageHead title="Tax returns" line="Your VAT return, worked out from the ledger: every invoice, credit note and bill posted in the period, box by box. File it with the tax office, then record it here to lock the period.">
      <button className="primary" onClick={() => setCreating(true)}>New return</button>
    </PageHead>
  );

  if (error) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Tax returns didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  return (
    <div className="stack">
      <AccountingNav />
      {head}
      {id ? (
        <ReturnView id={id} canEdit={canEdit} isManager={account?.isManager !== false} onBack={() => { openReturn(null); load(); }} onChanged={load} />
      ) : (
        <>
          {(() => {
            const drafts = data.returns.filter((r) => r.status === 'draft');
            if (!drafts.length) return null;
            return (
              <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
                <strong>Needs attention</strong>
                <ul>
                  <li><b>{drafts.length}</b> {drafts.length === 1 ? 'return is' : 'returns are'} still a draft: {drafts.slice(0, 3).map((r) => `${formatDate(r.period_from)} to ${formatDate(r.period_to)}`).join('; ')}. File {drafts.length === 1 ? 'it' : 'them'} with the tax office, then record as filed to lock the period. <button type="button" className="link" onClick={() => openReturn(drafts[0].id)}>Open the oldest</button></li>
                </ul>
              </div>
            );
          })()}
          <section className="card">
            {data.returns.length === 0 ? (
              <EmptyState icon="invoice" title="No returns yet" line="Start one for last month or last quarter. It fills itself in from your ledger." action={canEdit ? { label: 'New return', onClick: () => setCreating(true) } : undefined} />
            ) : (
              <div className="table-wrap">
                <table className={k.collapse}>
                  <thead><tr><th>Period</th><th className={k.lo}>Return</th><th>Status</th><th className={k.lo}>Filed</th><th className={k.lo}>Reference</th><th className="num">Net VAT</th></tr></thead>
                  <tbody>
                    {data.returns.map((r) => (
                      <tr key={r.id} {...rowOpener(() => openReturn(r.id))}>
                        <td><strong>{formatDate(r.period_from)} to {formatDate(r.period_to)}</strong></td>
                        <td className={k.lo}>{LAYOUTS[r.layout]}</td>
                        <td><span className={`badge ${r.status === 'filed' ? 'approved' : ''}`}>{r.status === 'filed' ? 'Filed' : 'Draft'}</span></td>
                        <td className={k.lo}>{r.filed_on ? formatDate(r.filed_on) : ''}</td>
                        <td className={k.lo}>{r.filed_reference || ''}</td>
                        <td className="num">{r.net !== null ? <Amount value={r.net} currency={r.currency || data.base_currency} /> : <span className="muted small">Open to see</span>}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
          <SettingsCard data={data} canEdit={canEdit} onSaved={load} />
          <p className="muted small">Sales tax worked out by the customer’s address, as in the United States, isn’t covered here.</p>
        </>
      )}
      {creating && <NewReturn defaultLayout={data.ksa ? 'ksa_vat' : 'generic'} onClose={() => setCreating(false)} onCreated={(rid) => { setCreating(false); load(); openReturn(rid); }} />}
    </div>
  );
}

function NewReturn({ defaultLayout, onClose, onCreated }: { defaultLayout: string; onClose: () => void; onCreated: (id: string) => void }) {
  const periods = lastPeriods();
  const [form, setForm] = useState({ layout: defaultLayout, from: periods[1].from, to: periods[1].to });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        const rid = await rpc<string>('einvoice', 'create_tax_return', { p_layout: form.layout, p_from: form.from, p_to: form.to });
        toast.success('Return started', { detail: 'The figures come straight from your ledger.' });
        onCreated(rid);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="New return" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Layout
            <select value={form.layout} onChange={(ev) => setForm({ ...form, layout: ev.target.value })}>
              <option value="ksa_vat">{LAYOUTS.ksa_vat}</option>
              <option value="generic">{LAYOUTS.generic}</option>
            </select>
          </label>
          <label>From<input type="date" required value={form.from} onChange={(ev) => setForm({ ...form, from: ev.target.value })} /></label>
          <label>To<input type="date" required value={form.to} onChange={(ev) => setForm({ ...form, to: ev.target.value })} /></label>
        </div>
        <div className={e.periods}>
          {periods.map((p) => <button type="button" key={p.label} className="small" onClick={() => setForm({ ...form, from: p.from, to: p.to })}>{p.label}</button>)}
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Start return</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function SettingsCard({ data, canEdit, onSaved }: { data: Overview; canEdit: boolean; onSaved: () => void }) {
  const s = data.settings;
  const [form, setForm] = useState({ untaxed_sales: s?.untaxed_sales || 'O', untaxed_purchases: s?.untaxed_purchases || 'O', sar_rate: s?.sar_rate ? String(Number(s.sar_rate)) : '' });
  const { busy, run } = useSubmit();
  const [error, setError] = useState('');
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try { await rpc('einvoice', 'save_tax_settings', { p_data: form }); toast.success('Saved'); setError(''); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <section className="card">
      <h3 className={e.title}>How lines are reported <span className="muted small">Each tax rate’s category is set on the <Link href="/dashboard/accounting/e-invoicing?tab=details">e-invoicing page</Link>; these cover lines with no tax rate.</span></h3>
      <form onSubmit={submit}>
        <fieldset className="form-grid" disabled={!canEdit || busy} style={{ border: 0, padding: 0, margin: 0 }}>
          <label>Sales lines with no tax rate
            <select value={form.untaxed_sales} onChange={(ev) => setForm({ ...form, untaxed_sales: ev.target.value })}>
              <option value="O">Out of scope (not reported)</option>
              <option value="Z">Zero-rated</option>
              <option value="ZX">Zero-rated export</option>
              <option value="ZC">Zero-rated healthcare or education for citizens</option>
              <option value="E">Exempt</option>
            </select>
          </label>
          <label>Purchase lines with no tax rate
            <select value={form.untaxed_purchases} onChange={(ev) => setForm({ ...form, untaxed_purchases: ev.target.value })}>
              <option value="O">Out of scope (not reported)</option>
              <option value="Z">Zero-rated</option>
              <option value="E">Exempt</option>
            </select>
          </label>
          {data.base_currency !== 'SAR' && (
            <label>Riyals per 1 {data.base_currency}
              <input type="number" min="0" step="0.00000001" value={form.sar_rate} onChange={(ev) => setForm({ ...form, sar_rate: ev.target.value })} placeholder={data.base_currency === 'USD' ? '3.75' : ''} />
              <span className="muted small">Your books are in {data.base_currency}. Saudi returns and e-invoices also need riyals.</span>
            </label>
          )}
        </fieldset>
        <ErrorNotice message={error} />
        {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>}
      </form>
    </section>
  );
}

function ReturnView({ id, canEdit, isManager, onBack, onChanged }: { id: string; canEdit: boolean; isManager: boolean; onBack: () => void; onChanged: () => void }) {
  const [r, setR] = useState<Return | null>(null);
  const [error, setError] = useState('');
  const [picked, setPicked] = useState<string | null>(null);
  const [filing, setFiling] = useState(false);
  const [inputs, setInputs] = useState({ corrections: '0', credit_carried: '0', notes: '' });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const next = await rpc<Return>('einvoice', 'tax_return', { p_id: id });
      setR(next);
      setInputs({ corrections: String(Number(next.corrections)), credit_carried: String(Number(next.credit_carried)), notes: next.notes || '' });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  if (error) return <div className="stack"><ErrorNotice title="That return didn’t load" message={error} onRetry={load} /><div><button className="always" onClick={onBack}>All returns</button></div></div>;
  if (!r) return <SkeletonTable rows={10} columns={5} />;

  const f = r.figures;
  const c = f.currency;
  const draft = r.status === 'draft';
  const resultBox = r.layout === 'ksa_vat' ? '16' : '12';
  const net = f.boxes.find((b) => b.box === resultBox)?.vat || 0;
  const sorted = [...f.boxes].sort((a, b) => Number(a.box) - Number(b.box));
  const lines = picked ? f.lines.filter((l) => (picked === 'oos' ? l.box === null : l.box === picked)) : [];
  const oos = typeof f.out_of_scope === 'number' ? { sales: f.out_of_scope, purchases: 0 } : f.out_of_scope;
  const totalBox = (b: Box) => b.kind === 'total' ? (b.side === 'sales' ? sorted.filter((x) => x.side === 'sales' && x.kind === 'line').map((x) => x.box) : sorted.filter((x) => x.side === 'purchases' && x.kind === 'line').map((x) => x.box)) : [];

  const saveInputs = () => run(async () => {
    try { await rpc('einvoice', 'save_tax_return', { p_id: r.id, p_data: inputs }); toast.success('Saved'); load(); } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
  });
  const remove = async () => (await confirmDialog(`Delete the draft return for ${formatDate(r.period_from)} to ${formatDate(r.period_to)}? You can start it again from the ledger.`)) && run(async () => {
    try { await rpc('einvoice', 'delete_tax_return', { p_id: r.id }); toast.info('Draft deleted'); onChanged(); onBack(); } catch (err: any) { toast.error('Not deleted', { detail: err.message }); }
  });
  const exportCsv = () => {
    const rows: (string | number | null)[][] = [[LAYOUTS[r.layout], `${r.period_from} to ${r.period_to}`, r.status, r.filed_reference || ''], [], ['Box', 'Description', `Amount (${c})`, `Adjustment (${c})`, `VAT (${c})`]];
    for (const b of sorted) rows.push([b.box, b.label, b.amount ?? '', b.adjustment ?? '', b.vat]);
    rows.push([], ['Box', 'Type', 'Number', 'Date', 'Posted', 'Customer or vendor', 'Category', 'Adjustment', `Net (${c})`, `VAT (${c})`]);
    for (const l of f.lines) rows.push([l.box ?? 'Not reported', KIND[l.source_type], l.number, l.doc_date, l.entry_date, l.party, categoryName(l.category), l.adjustment ? 'Yes' : 'No', l.net, l.vat]);
    downloadCsv(`vat-return-${r.period_from}-to-${r.period_to}.csv`, rows);
  };

  return (
    <div className="stack">
      <div className="row-actions">
        <button className="always" onClick={onBack}>All returns</button>
        <button className="always" onClick={exportCsv}>Export CSV</button>
        {draft && canEdit && <button className="danger" onClick={remove} disabled={busy}>Delete draft</button>}
        {draft && canEdit && isManager && <button className="primary" onClick={() => setFiling(true)}>Record as filed</button>}
      </div>

      <section className="card">
        <h3 className={e.title}>{LAYOUTS[r.layout]}, {formatDate(r.period_from)} to {formatDate(r.period_to)} <span className={`badge ${draft ? '' : 'approved'}`}>{draft ? 'Draft' : 'Filed'}</span></h3>
        {!draft && (
          <div className={e.filed}>
            <strong>Filed on {formatDate(r.filed_on)}, reference {r.filed_reference}</strong>
            <span className="small">These figures are frozen as filed.{r.lock_date && r.lock_date >= r.period_to ? ` The books are locked up to ${formatDate(r.lock_date)}.` : ''}</span>
            {r.changed_since_filing ? <span className="small">Since filing, entries in this period changed the VAT by <Amount value={r.changed_since_filing} currency={c} />. Put that in the corrections box of your next return.</span> : null}
          </div>
        )}
        {f.needs_rate && <FieldError block>Your books are in {f.base_currency}, and ZATCA needs riyals. Set the riyal exchange rate on the returns list, and the amounts below convert.</FieldError>}
        {f.factor !== 1 && <p className="muted small">Converted from {f.base_currency} at {Number(f.factor)} riyals each.</p>}
        {f.ledger.difference !== 0 && <p className="notice">The boxes and the VAT account differ by <Amount value={f.ledger.difference} currency={c} /> for this period, usually from rounding or a document changed after posting. Check the lines below.</p>}

        <div className="table-wrap">
          <table className={e.boxes}>
            <thead><tr><th>Box</th><th>Description</th><th className="num">Amount</th><th className="num">Adjustment</th><th className="num">VAT</th></tr></thead>
            <tbody>
              {sorted.map((b, i) => {
                const prev = sorted[i - 1];
                const heading = b.side && b.side !== prev?.side ? (b.side === 'sales' ? 'Sales' : 'Purchases') : (!b.side && prev?.side ? 'Totals' : null);
                const clickable = b.kind === 'line';
                return [
                  heading && <tr key={`h-${b.box}`}><td colSpan={5} className={e.side}>{heading}</td></tr>,
                  <tr key={b.box} className={`${b.kind === 'total' ? e.total : ''} ${b.kind === 'result' ? e.result : ''} ${clickable ? e.clickable : ''} ${picked === b.box ? e.picked : ''}`}
                    onClick={clickable ? () => setPicked(picked === b.box ? null : b.box) : undefined}
                    title={b.kind === 'total' ? `Boxes ${totalBox(b).join(', ')}` : undefined}>
                    <td className={e.box}>{b.box}</td>
                    <td className="wrap">{b.label}{clickable && <span className="muted small"> · {f.lines.filter((l) => l.box === b.box).length} documents</span>}</td>
                    <td className="num">{b.amount !== undefined && b.amount !== null ? <Amount value={b.amount} currency={c} /> : ''}</td>
                    <td className="num">{b.adjustment !== undefined && b.adjustment !== null ? <Amount value={b.adjustment} currency={c} blankZero /> : ''}</td>
                    <td className="num">
                      {b.kind === 'input' && draft && canEdit ? (
                        <input type="number" step="0.01" min={b.box === (r.layout === 'ksa_vat' ? '15' : '11') ? '0' : undefined} aria-label={b.label}
                          value={b.box === (r.layout === 'ksa_vat' ? '14' : '10') ? inputs.corrections : inputs.credit_carried}
                          onChange={(ev) => setInputs({ ...inputs, [b.box === (r.layout === 'ksa_vat' ? '14' : '10') ? 'corrections' : 'credit_carried']: ev.target.value })} />
                      ) : <Amount value={b.vat} currency={c} strong={b.kind === 'result'} />}
                    </td>
                  </tr>
                ];
              })}
            </tbody>
          </table>
        </div>
        {draft && canEdit && (
          <div className="form-actions">
            <label style={{ flex: 1 }}>Notes<input maxLength={2000} value={inputs.notes} onChange={(ev) => setInputs({ ...inputs, notes: ev.target.value })} placeholder="Anything to remember about this return" /></label>
            <button onClick={saveInputs} disabled={busy}>Save changes</button>
          </div>
        )}
        <p className="muted small">
          {net >= 0 ? <>You owe <Amount value={net} currency={c} strong />.</> : <>You can reclaim <Amount value={-net} currency={c} strong />.</>}
          {' '}Out of scope and not reported: sales <Amount value={oos.sales} currency={c} />, purchases <Amount value={oos.purchases} currency={c} />{' '}
          <button className="link small always" onClick={() => setPicked(picked === 'oos' ? null : 'oos')}>{picked === 'oos' ? 'Hide' : 'Show'} them</button>.
          {' '}VAT account for the period: <Amount value={f.ledger.sales_vat} currency={c} /> on sales, <Amount value={f.ledger.purchase_vat} currency={c} /> on purchases{f.ledger.other ? <>, <Amount value={f.ledger.other} currency={c} /> other movements (payments and journals)</> : null}.
        </p>
      </section>

      {picked && (
        <section className="card">
          <h3 className={e.title}>{picked === 'oos' ? 'Not reported (out of scope)' : `Box ${picked}: ${f.boxes.find((b) => b.box === picked)?.label}`} <span className="muted small">{lines.length} documents</span></h3>
          {lines.length === 0 ? <p className="muted">Nothing in this box for the period.</p> : (
            <div className="table-wrap">
              <table>
                <thead><tr><th>Document</th><th>Date</th><th>Posted</th><th>Customer or vendor</th><th>Category</th><th className="num">Net</th><th className="num">VAT</th></tr></thead>
                <tbody>
                  {lines.map((l) => (
                    <tr key={`${l.source_id}-${l.category}-${l.adjustment}`}>
                      <td>
                        {l.source_type === 'invoice' ? <Link href={`/dashboard/accounting/invoice/${l.source_id}`}><strong>{l.number}</strong></Link> : <strong>{l.number}</strong>}
                        <div className="muted small">{KIND[l.source_type]}{l.adjustment ? ', adjustment' : ''}</div>
                      </td>
                      <td>{formatDate(l.doc_date)}</td>
                      <td>{formatDate(l.entry_date)}</td>
                      <td className="wrap">{l.party || ''}</td>
                      <td>{categoryName(l.category)}</td>
                      <td className="num"><Amount value={l.net} currency={c} /></td>
                      <td className="num"><Amount value={l.vat} currency={c} /></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </section>
      )}

      {filing && <FileForm ret={r} net={net} currency={c} onClose={() => setFiling(false)} onFiled={() => { setFiling(false); celebrate(); load(); onChanged(); }} />}
    </div>
  );
}

function FileForm({ ret, net, currency, onClose, onFiled }: { ret: Return; net: number; currency: string; onClose: () => void; onFiled: () => void }) {
  const [form, setForm] = useState({ reference: '', filed_on: today(), lock: true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (ev: FormEvent) => {
    ev.preventDefault();
    run(async () => {
      try {
        await rpc('einvoice', 'file_tax_return', { p_id: ret.id, p_reference: form.reference, p_filed_on: form.filed_on, p_lock: form.lock });
        toast.success('Return recorded as filed', { detail: form.lock ? `The books are locked up to ${formatDate(ret.period_to)}` : 'The figures are frozen' });
        onFiled();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Record as filed" onClose={onClose}>
      <form onSubmit={submit}>
        <p>File the return with the tax office first (for Saudi Arabia, on the ZATCA portal), then record it here. {net >= 0 ? 'Net VAT due' : 'VAT to reclaim'}: <Amount value={Math.abs(net)} currency={currency} strong />.</p>
        <div className="form-grid">
          <label>Reference from the tax office<input required maxLength={100} value={form.reference} onChange={(ev) => setForm({ ...form, reference: ev.target.value })} /></label>
          <label>Filed on<input type="date" required max={today()} value={form.filed_on} onChange={(ev) => setForm({ ...form, filed_on: ev.target.value })} /></label>
        </div>
        <label className="small" style={{ display: 'flex', gap: 8, alignItems: 'center', marginTop: 12 }}>
          <input type="checkbox" checked={form.lock} onChange={(ev) => setForm({ ...form, lock: ev.target.checked })} /> Lock the books up to {formatDate(ret.period_to)}, so nothing can be posted into a filed period
        </label>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Record as filed</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
