import { FormEvent, useCallback, useEffect, useState } from 'react';
import EmptyState from '@/components/EmptyState';
import Segmented from '@/components/ui/Segmented';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import AccountingNav from '@/components/AccountingNav';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { downloadCsv } from '@/lib/csv';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/accounting.module.css';

export default function Withholding() {
  return <AppShell><WithholdingApp /></AppShell>;
}

type Rule = { id: string; name: string; vendor_type: string | null; country: string | null; service_category: string | null;
  rate: number; threshold: number; effective_from: string; effective_to: string | null; is_active: boolean };
type Vendor = { id: string; name: string; vendor_type: string; country: string | null; service_category: string | null; wht_exempt: boolean;
  wht_certificate_ref: string | null; is_1099: boolean; tin: string | null; form_1099: string; box_1099: string };
type Bill = { id: string; bill_number: string; vendor: string; vendor_id: string; due_date: string; balance: number };
type Deduction = { id: string; pay_date: string; bill_number: string; vendor: string; vendor_id: string; gross: number; rate: number;
  wht: number; net: number; certificate: string | null; remittance: string | null };
type Certificate = { id: string; number: string; vendor: string; tin: string | null; period_from: string; period_to: string; gross: number; wht: number };
type Remittance = { id: string; number: string; remit_date: string; bank: string; period_from: string; period_to: string; amount: number; reference: string | null };
type Overview = { payable: number; unremitted: number; rules: Rule[]; vendors: Vendor[]; open_bills: Bill[];
  banks: { id: string; code: string; name: string }[]; deductions: Deduction[]; certificates: Certificate[]; remittances: Remittance[] };
type Row1099 = { name: string; tin: string | null; address: string | null; form: string; box: string; paid: number; withheld: number;
  total: number; reportable: boolean; missing_tin: boolean };

type Tab = 'pay' | 'rules' | 'vendors' | 'certificates' | 'remit' | '1099';
const VENDOR_TYPES = ['individual', 'company', 'partnership', 'non_resident', 'government', 'other'];
const label = (s: string) => s.replace('_', '-').replace(/^./, (c) => c.toUpperCase());

function monthStart() {
  const d = today();
  return `${d.slice(0, 8)}01`;
}

function WithholdingApp() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('pay');
  const canEdit = !!useAccount()?.canEdit;

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'wht_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Withholding tax" line="Withhold tax when you pay vendors, pay the net to them, and hold the rest in 2170 Withholding Tax Payable until you pay it to the tax authority. Also tracks US 1099 vendors." />
      {data && (
        <div className="card">
          <p>Withholding tax payable (2170): <strong>{money(data.payable)}</strong> · Withheld but not yet paid over: <strong>{money(data.unremitted)}</strong></p>
        </div>
      )}
      <FilterPills<Tab> label="Section" value={tab} onChange={setTab} options={[
        { id: 'pay', label: 'Pay a bill' }, { id: 'rules', label: 'Rules' }, { id: 'vendors', label: 'Vendors' },
        { id: 'certificates', label: 'Certificates' }, { id: 'remit', label: 'Pay to authority' }, { id: '1099', label: '1099' }]} />
      <ErrorNotice title="Withholding tax didn’t load" message={error} onRetry={() => { load(); }} />
      {data && (() => {
        const noCert = data.deductions.filter((d) => !d.certificate).length;
        const noTin = data.vendors.filter((v) => v.is_1099 && !v.tin).length;
        if (!(Number(data.unremitted) > 0) && !noCert && !noTin) return null;
        return (
          <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
            <strong>Needs attention</strong>
            <ul>
              {Number(data.unremitted) > 0 && <li><b>{money(data.unremitted)}</b> withheld but not yet paid to the tax authority. <button type="button" className="link" onClick={() => setTab('remit')}>Pay it over</button></li>}
              {noCert > 0 && <li><b>{noCert}</b> {noCert === 1 ? 'deduction has' : 'deductions have'} no certificate issued to the vendor. <button type="button" className="link" onClick={() => setTab('certificates')}>Issue certificates</button></li>}
              {noTin > 0 && <li><b>{noTin}</b> 1099 {noTin === 1 ? 'vendor is' : 'vendors are'} missing a TIN. <button type="button" className="link" onClick={() => setTab('vendors')}>Add them</button></li>}
            </ul>
          </div>
        );
      })()}
      {!data ? <SkeletonTable rows={6} columns={5} /> : (
        <>
          {tab === 'pay' && <PayBill data={data} canEdit={canEdit} onDone={load} />}
          {tab === 'rules' && <Rules data={data} canEdit={canEdit} onDone={load} />}
          {tab === 'vendors' && <Vendors data={data} canEdit={canEdit} onDone={load} />}
          {tab === 'certificates' && <Certificates data={data} canEdit={canEdit} onDone={load} />}
          {tab === 'remit' && <Remit data={data} canEdit={canEdit} onDone={load} />}
          {tab === '1099' && <Report1099 />}
        </>
      )}
    </div>
  );
}

function PayBill({ data, canEdit, onDone }: { data: Overview; canEdit: boolean; onDone: () => void }) {
  const [form, setForm] = useState({ bill: '', bank: data.banks[0]?.id || '', date: today(), amount: '', rate: '', reference: '' });
  const [preview, setPreview] = useState<{ rate: number; wht: number; net: number; note: string } | null>(null);
  const { busy, run } = useSubmit();
  const bill = data.open_bills.find((b) => b.id === form.bill);

  useEffect(() => {
    if (!form.bill || !Number(form.amount)) { setPreview(null); return; }
    let live = true;
    rpc<any>('accounting', 'wht_preview', { p_bill: form.bill, p_amount: Number(form.amount), p_date: form.date })
      .then((p) => { if (live) setPreview(p); }).catch(() => { if (live) setPreview(null); });
    return () => { live = false; };
  }, [form.bill, form.amount, form.date]);

  const rate = form.rate !== '' ? Number(form.rate) : preview?.rate ?? 0;
  const wht = Math.round(Number(form.amount || 0) * rate) / 100;

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<any>('accounting', 'pay_bill_with_wht', {
          p_bill: form.bill, p_bank: form.bank, p_date: form.date, p_gross: Number(form.amount),
          p_reference: form.reference || null, p_rate: form.rate === '' ? null : Number(form.rate)
        });
        toast.success('Bill paid with withholding', { detail: `${money(res.net)} paid to the vendor, ${money(res.wht)} withheld` });
        setForm({ ...form, bill: '', amount: '', rate: '', reference: '' });
        await onDone();
      } catch (err: any) {
        toast.error('Could not pay', { detail: err.message });
      }
    });
  };

  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={submit}>
          <h2>Pay a bill with withholding</h2>
          <div className="form-grid">
            <label>Bill
              <select required value={form.bill} onChange={(e) => {
                const b = data.open_bills.find((x) => x.id === e.target.value);
                setForm({ ...form, bill: e.target.value, amount: b ? String(b.balance) : '' });
              }}>
                <option value="">Choose…</option>
                {data.open_bills.map((b) => <option key={b.id} value={b.id}>{b.bill_number} · {b.vendor} · {money(b.balance)}</option>)}
              </select>
            </label>
            <label>Amount to settle<input required type="number" min="0.01" step="0.01" max={bill?.balance} value={form.amount} onChange={(e) => setForm({ ...form, amount: e.target.value })} /></label>
            <label>Rate override (%)<input type="number" min="0" max="99" step="0.01" placeholder={preview ? String(preview.rate) : 'from rules'} value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} /></label>
            <label>Pay from
              <select required value={form.bank} onChange={(e) => setForm({ ...form, bank: e.target.value })}>
                {data.banks.map((b) => <option key={b.id} value={b.id}>{b.code} {b.name}</option>)}
              </select>
            </label>
            <label>Date<input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            <label>Reference<input value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></label>
          </div>
          {Number(form.amount) > 0 && (
            <p>Settles {money(form.amount)}: <strong>{money(Number(form.amount) - wht)}</strong> to the vendor and <strong>{money(wht)}</strong> withheld at {rate}%.
              {preview && form.rate === '' && <span className="muted"> {preview.note}</span>}</p>
          )}
          <div className="form-actions"><button className="primary" disabled={busy}>Pay</button></div>
        </form>
      )}
      <div className="card table-wrap" aria-live="polite">
        <h2>Withholding history</h2>
        {data.deductions.length === 0 ? <EmptyState compact icon="money" title="Nothing withheld yet" line="Tax withheld from vendor payments shows here." /> : (
          <table className={k.collapse}>
            <thead><tr><th>Date</th><th className={k.lo}>Bill</th><th>Vendor</th><th className={`num ${k.lo}`}>Settled</th><th className={`num ${k.lo}`}>Rate</th><th className="num">Withheld</th><th className={`num ${k.lo}`}>Paid</th><th>Certificate</th><th>Paid over</th></tr></thead>
            <tbody>{data.deductions.map((d) => (
              <tr key={d.id}>
                <td>{formatDate(d.pay_date)}</td><td className={k.lo}>{d.bill_number}</td><td>{d.vendor}</td><td className={`num ${k.lo}`}>{money(d.gross)}</td>
                <td className={`num ${k.lo}`}>{Number(d.rate)}%</td><td className="num">{money(d.wht)}</td><td className={`num ${k.lo}`}>{money(d.net)}</td>
                <td>{d.certificate || '—'}</td><td>{d.remittance || '—'}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Rules({ data, canEdit, onDone }: { data: Overview; canEdit: boolean; onDone: () => void }) {
  const blank = { name: '', vendor_type: '', country: '', service_category: '', rate: '', threshold: '0', effective_from: '' };
  const [form, setForm] = useState(blank);
  const { busy, run } = useSubmit();
  const call = (payload: Record<string, unknown>, message: string) => run(async () => {
    try {
      await rpc('accounting', 'wht_save_rule', { p_data: payload });
      toast.success(message);
      await onDone();
      return true;
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
      return false;
    }
  });
  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={async (e) => { e.preventDefault(); if (await call(form, 'Rule added')) setForm(blank); }}>
          <h2>Add a rule</h2>
          <p className="muted">Leave a field blank to match any vendor. The most specific matching rule wins. Nothing is withheld below the threshold.</p>
          <div className="form-grid">
            <label>Name<input required placeholder="Professional services 10%" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Vendor type
              <select value={form.vendor_type} onChange={(e) => setForm({ ...form, vendor_type: e.target.value })}>
                <option value="">Any</option>{VENDOR_TYPES.map((t) => <option key={t} value={t}>{label(t)}</option>)}
              </select>
            </label>
            <label>Vendor country<input maxLength={2} placeholder="Any" value={form.country} onChange={(e) => setForm({ ...form, country: e.target.value.toUpperCase() })} /></label>
            <label>Service category<input placeholder="Any" value={form.service_category} onChange={(e) => setForm({ ...form, service_category: e.target.value })} /></label>
            <label>Rate (%)<input required type="number" min="0" max="99" step="0.01" value={form.rate} onChange={(e) => setForm({ ...form, rate: e.target.value })} /></label>
            <label>Threshold per payment<input type="number" min="0" step="0.01" value={form.threshold} onChange={(e) => setForm({ ...form, threshold: e.target.value })} /></label>
            <label>Effective from<input type="date" value={form.effective_from} onChange={(e) => setForm({ ...form, effective_from: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Add rule</button></div>
        </form>
      )}
      <div className="card table-wrap">
        {data.rules.length === 0 ? <EmptyState compact icon="money" title="No rules yet" line="Add a withholding rate for a payment type." /> : (
          <table>
            <thead><tr><th>Name</th><th>Vendor type</th><th>Country</th><th>Service</th><th className="num">Rate</th><th className="num">Threshold</th><th>Status</th><th /></tr></thead>
            <tbody>{data.rules.map((r) => (
              <tr key={r.id}>
                <td>{r.name}</td><td>{r.vendor_type ? label(r.vendor_type) : 'Any'}</td><td>{r.country || 'Any'}</td><td>{r.service_category || 'Any'}</td>
                <td className="num">{Number(r.rate)}%</td><td className="num">{money(r.threshold)}</td><td>{r.is_active ? 'Active' : 'Off'}</td>
                <td>{canEdit && <button disabled={busy} onClick={() => call({ id: r.id, is_active: !r.is_active }, r.is_active ? 'Rule turned off' : 'Rule turned on')}>{r.is_active ? 'Turn off' : 'Turn on'}</button>}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Vendors({ data, canEdit, onDone }: { data: Overview; canEdit: boolean; onDone: () => void }) {
  const [edit, setEdit] = useState<Vendor | null>(null);
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'all' | '1099' | 'exempt'>('all');
  const { busy, run } = useSubmit();
  const needle = q.trim().toLowerCase();
  const inShow = (v: Vendor, f: string) => f === 'all' ? true : f === '1099' ? v.is_1099 : v.wht_exempt;
  const vc = (f: string) => data.vendors.filter((v) => inShow(v, f)).length;
  const vendors = data.vendors.filter((v) => inShow(v, show) && (!needle || [v.name, v.tin, v.country, v.service_category].some((x) => String(x || '').toLowerCase().includes(needle))));
  const save = () => run(async () => {
    if (!edit) return;
    try {
      await rpc('accounting', 'wht_save_vendor', { p_vendor: edit.id, p_data: edit });
      toast.success('Vendor tax details saved', { detail: edit.name });
      setEdit(null);
      await onDone();
    } catch (err: any) {
      toast.error('Could not save', { detail: err.message });
    }
  });
  return (
    <div className="card table-wrap">
      <div className={k.listBar}>
        <label className={k.search}><span className="sr-only">Search vendors</span>
          <input type="search" placeholder="Search vendor, TIN or country" value={q} onChange={(e) => setQ(e.target.value)} /></label>
        <Segmented label="Show vendors" size="sm" value={show} onChange={setShow} options={[
          { value: 'all', label: `All ${vc('all')}` }, { value: '1099', label: `1099 ${vc('1099')}` }, { value: 'exempt', label: `Exempt ${vc('exempt')}` }]} />
      </div>
      {vendors.length === 0 ? <EmptyState compact icon="search" title="No vendors match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /> : (
      <table className={edit ? undefined : k.collapse}>
        <thead><tr><th>Vendor</th><th>Type</th><th className={k.lo}>Country</th><th className={k.lo}>Service</th><th>Exempt</th><th>1099</th><th>TIN</th><th className={k.lo}>Form / box</th><th /></tr></thead>
        <tbody>{vendors.map((v) => edit?.id === v.id ? (
          <tr key={v.id}>
            <td>{v.name}</td>
            <td><select aria-label="Vendor type" value={edit.vendor_type} onChange={(e) => setEdit({ ...edit, vendor_type: e.target.value })}>
              {VENDOR_TYPES.map((t) => <option key={t} value={t}>{label(t)}</option>)}</select></td>
            <td className={k.lo}><input aria-label="Country" maxLength={2} value={edit.country || ''} onChange={(e) => setEdit({ ...edit, country: e.target.value.toUpperCase() })} /></td>
            <td className={k.lo}><input aria-label="Service category" value={edit.service_category || ''} onChange={(e) => setEdit({ ...edit, service_category: e.target.value })} /></td>
            <td><input type="checkbox" aria-label="Exempt from withholding" checked={edit.wht_exempt} onChange={(e) => setEdit({ ...edit, wht_exempt: e.target.checked })} /></td>
            <td><input type="checkbox" aria-label="1099 vendor" checked={edit.is_1099} onChange={(e) => setEdit({ ...edit, is_1099: e.target.checked })} /></td>
            <td><input aria-label="TIN" value={edit.tin || ''} onChange={(e) => setEdit({ ...edit, tin: e.target.value })} /></td>
            <td className={k.lo}>
              <select aria-label="1099 form" value={edit.form_1099} onChange={(e) => setEdit({ ...edit, form_1099: e.target.value, box_1099: e.target.value === 'NEC' ? '1' : '7' })}>
                <option value="NEC">1099-NEC</option><option value="MISC">1099-MISC</option>
              </select>
              <input aria-label="1099 box" value={edit.box_1099} onChange={(e) => setEdit({ ...edit, box_1099: e.target.value })} />
            </td>
            <td><div className="row-actions"><button className="small primary" disabled={busy} onClick={save}>Save</button><button className="small" onClick={() => setEdit(null)}>Cancel</button></div></td>
          </tr>
        ) : (
          <tr key={v.id}>
            <td>{v.name}</td><td>{label(v.vendor_type)}</td><td className={k.lo}>{v.country || ''}</td><td className={k.lo}>{v.service_category || ''}</td>
            <td>{v.wht_exempt ? 'Yes' : ''}</td><td>{v.is_1099 ? 'Yes' : ''}</td><td>{v.tin || ''}</td>
            <td className={k.lo}>{v.is_1099 ? `${v.form_1099} box ${v.box_1099}` : ''}</td>
            <td>{canEdit && <button className="small" onClick={() => setEdit(v)} aria-label={`Edit tax details for ${v.name}`}>Edit</button>}</td>
          </tr>
        ))}</tbody>
      </table>
      )}
    </div>
  );
}

function Certificates({ data, canEdit, onDone }: { data: Overview; canEdit: boolean; onDone: () => void }) {
  const [form, setForm] = useState({ vendor: '', from: monthStart(), to: today() });
  const { busy, run } = useSubmit();
  const vendorsWithWht = data.vendors.filter((v) => data.deductions.some((d) => d.vendor_id === v.id && !d.certificate && Number(d.wht) > 0));
  const issue = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('accounting', 'wht_issue_certificate', { p_vendor: form.vendor, p_from: form.from, p_to: form.to });
        toast.success('Certificate issued');
        await onDone();
      } catch (err: any) {
        toast.error('Could not issue', { detail: err.message });
      }
    });
  };
  const print = (c: Certificate) => {
    const w = window.open('', '_blank');
    if (!w) return;
    const esc = (s: string) => s.replace(/[&<>"]/g, (ch) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[ch] as string));
    w.document.write(`<title>${esc(c.number)}</title><body style="font-family:sans-serif;max-width:640px;margin:40px auto">
      <h1>Withholding tax certificate ${esc(c.number)}</h1>
      <p>Vendor: <b>${esc(c.vendor)}</b>${c.tin ? ` · Tax ID ${esc(c.tin)}` : ''}</p>
      <p>Period: ${esc(formatDate(c.period_from))} to ${esc(formatDate(c.period_to))}</p>
      <p>Gross amount paid: ${esc(money(c.gross))}<br/>Tax withheld: <b>${esc(money(c.wht))}</b></p>
      <p>This certifies that the tax above was withheld from payments to the vendor.</p></body>`);
    w.document.close();
    w.print();
  };
  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={issue}>
          <h2>Issue a certificate</h2>
          <div className="form-grid">
            <label>Vendor
              <select required value={form.vendor} onChange={(e) => setForm({ ...form, vendor: e.target.value })}>
                <option value="">Choose…</option>
                {vendorsWithWht.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
              </select>
            </label>
            <label>From<input type="date" required value={form.from} onChange={(e) => setForm({ ...form, from: e.target.value })} /></label>
            <label>To<input type="date" required value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} /></label>
          </div>
          <div className="form-actions"><button className="primary" disabled={busy}>Issue certificate</button></div>
        </form>
      )}
      <div className="card table-wrap">
        {data.certificates.length === 0 ? <EmptyState compact icon="money" title="No certificates yet" /> : (
          <table>
            <thead><tr><th>Number</th><th>Vendor</th><th>Period</th><th className="num">Gross</th><th className="num">Withheld</th><th /></tr></thead>
            <tbody>{data.certificates.map((c) => (
              <tr key={c.id}>
                <td>{c.number}</td><td>{c.vendor}</td><td>{formatDate(c.period_from)} – {formatDate(c.period_to)}</td>
                <td className="num">{money(c.gross)}</td><td className="num">{money(c.wht)}</td>
                <td><button onClick={() => print(c)}>Print</button></td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Remit({ data, canEdit, onDone }: { data: Overview; canEdit: boolean; onDone: () => void }) {
  const [form, setForm] = useState({ bank: data.banks[0]?.id || '', date: today(), from: monthStart(), to: today(), reference: '' });
  const { busy, run } = useSubmit();
  const due = data.deductions.filter((d) => !d.remittance && d.pay_date >= form.from && d.pay_date <= form.to).reduce((s, d) => s + Number(d.wht), 0);
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const res = await rpc<any>('accounting', 'wht_remit', { p_bank: form.bank, p_date: form.date, p_from: form.from, p_to: form.to, p_reference: form.reference || null });
        toast.success('Withholding tax paid over', { detail: `${res.number}: ${money(res.amount)}` });
        await onDone();
      } catch (err: any) {
        toast.error('Could not record', { detail: err.message });
      }
    });
  };
  return (
    <>
      {canEdit && (
        <form className="card" onSubmit={submit}>
          <h2>Pay withheld tax to the authority</h2>
          <div className="form-grid">
            <label>Withheld from<input type="date" required value={form.from} onChange={(e) => setForm({ ...form, from: e.target.value })} /></label>
            <label>To<input type="date" required value={form.to} onChange={(e) => setForm({ ...form, to: e.target.value })} /></label>
            <label>Pay from
              <select required value={form.bank} onChange={(e) => setForm({ ...form, bank: e.target.value })}>
                {data.banks.map((b) => <option key={b.id} value={b.id}>{b.code} {b.name}</option>)}
              </select>
            </label>
            <label>Payment date<input type="date" required value={form.date} onChange={(e) => setForm({ ...form, date: e.target.value })} /></label>
            <label>Reference<input placeholder="Challan / receipt number" value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></label>
          </div>
          <p>Amount due for this period: <strong>{money(due)}</strong></p>
          <div className="form-actions"><button className="primary" disabled={busy || due <= 0}>Record payment</button></div>
        </form>
      )}
      <div className="card table-wrap">
        {data.remittances.length === 0 ? <EmptyState compact icon="money" title="Nothing paid over yet" /> : (
          <table>
            <thead><tr><th>Number</th><th>Date</th><th>Period</th><th>Bank</th><th>Reference</th><th className="num">Amount</th></tr></thead>
            <tbody>{data.remittances.map((m) => (
              <tr key={m.id}>
                <td>{m.number}</td><td>{formatDate(m.remit_date)}</td><td>{formatDate(m.period_from)} – {formatDate(m.period_to)}</td>
                <td>{m.bank}</td><td>{m.reference || ''}</td><td className="num">{money(m.amount)}</td>
              </tr>
            ))}</tbody>
          </table>
        )}
      </div>
    </>
  );
}

function Report1099() {
  const [year, setYear] = useState(new Date().getFullYear() - (new Date().getMonth() < 2 ? 1 : 0));
  const [rows, setRows] = useState<Row1099[] | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    rpc<{ vendors: Row1099[] }>('accounting', 'report_1099', { p_year: year })
      .then((r) => { setRows(r.vendors); setError(''); }).catch((err) => setError(err.message));
  }, [year]);
  const reportable = (rows || []).filter((r) => r.reportable);
  const exportCsv = () => downloadCsv(`1099-${year}.csv`, [
    ['Vendor', 'TIN', 'Address', 'Form', 'Box', 'Amount'],
    ...reportable.map((r) => [r.name, r.tin, r.address, `1099-${r.form}`, r.box, Number(r.total).toFixed(2)])
  ]);
  return (
    <div className="card table-wrap">
      <div className="page-head">
        <div>
          <h2>1099 reporting</h2>
          <p className="muted">Vendors marked for 1099 with payments of $600 or more in the year (cash paid plus any tax withheld). Mark vendors on the Vendors tab.</p>
        </div>
        <div className="actions">
          <label>Year<input type="number" value={year} onChange={(e) => setYear(Number(e.target.value))} /></label>
          <button type="button" disabled={reportable.length === 0} onClick={exportCsv}>Export CSV</button>
        </div>
      </div>
      <ErrorNotice message={error} />
      {!rows ? <SkeletonTable rows={3} columns={6} /> : rows.length === 0 ? <p className="muted">No 1099 vendors yet.</p> : (
        <table>
          <thead><tr><th>Vendor</th><th>TIN</th><th>Form</th><th className="num">Paid</th><th className="num">Withheld</th><th className="num">Total</th><th>Status</th></tr></thead>
          <tbody>{rows.map((r) => (
            <tr key={r.name}>
              <td>{r.name}</td><td>{r.tin || <FieldError>Missing</FieldError>}</td><td>1099-{r.form} box {r.box}</td>
              <td className="num">{money(r.paid)}</td><td className="num">{money(r.withheld)}</td><td className="num">{money(r.total)}</td>
              <td>{r.reportable ? (r.missing_tin ? 'Reportable, get TIN' : 'Reportable') : 'Under $600'}</td>
            </tr>
          ))}</tbody>
        </table>
      )}
    </div>
  );
}
