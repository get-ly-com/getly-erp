import Link from 'next/link';
import { useCallback, useEffect, useRef, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { NameWithAvatar } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import kit from '@/styles/accounting.module.css';
import FieldError from '@/components/FieldError';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Bill inbox: drop in supplier bills (PDF or photo), let AI read them, check side by side, then create the bill.
export default function BillInbox() {
  return <AppShell><Inbox /></AppShell>;
}

type Status = 'new' | 'extracted' | 'needs_review' | 'created' | 'rejected';
type Item = {
  id: string; file_name: string; mime_type: string; source: string; status: Status;
  vendor_name: string | null; vendor_matched: boolean; bill_number: string | null; bill_date: string | null;
  total: number | null; currency: string | null; duplicate: boolean; notes: number; bill_id: string | null; created_at: string;
};
type Line = { description: string | null; quantity: number | null; unit_price: number | null; tax: number | null; amount: number | null;
  account_id?: string | null; tax_rate_id?: string | null };
type Fields = { vendor_name?: string | null; vendor_tax_id?: string | null; bill_number?: string | null; po_number?: string | null;
  bill_date?: string | null; due_date?: string | null; currency?: string | null; subtotal?: number | null; tax_total?: number | null;
  total?: number | null; expense_category?: string | null; lines: Line[] };
type Detail = {
  id: string; file_name: string; storage_path: string; mime_type: string; source: string; status: Status;
  fields: Fields; confidence: Record<string, number>; vendor_id: string | null; vendor_score: number | null;
  po_id: string | null; account_id: string | null; review_notes: string[]; error: string | null; reject_reason: string | null;
  bill_id: string | null; bill_number: string | null;
  duplicate: null | { reason: string; bill: null | { id: string; bill_number: string; vendor_ref: string | null; bill_date: string; amount: number; currency: string; status: string };
    capture: null | { id: string; file_name: string; status: string } };
  purchase_orders: { id: string; po_number: string; vendor_id: string; amount: number; status: string }[];
  vendor_suggestions: { id: string; name: string; score: number }[];
};
type Vendor = { id: string; name: string };
type Account = { id: string; code: string; name: string; type: string };
type TaxRate = { id: string; name: string; rate: number; is_active?: boolean };

const LABEL: Record<Status, string> = { new: 'New', extracted: 'Read', needs_review: 'Needs review', created: 'Bill created', rejected: 'Rejected' };
const TABS: (Status | 'all')[] = ['all', 'new', 'needs_review', 'extracted', 'created', 'rejected'];
const TYPES = ['application/pdf', 'image/jpeg', 'image/png'];
const MAX = 10 * 1024 * 1024;
const INBOUND_DOMAIN = process.env.NEXT_PUBLIC_BILL_INBOUND_DOMAIN || '';
const WHATSAPP = process.env.NEXT_PUBLIC_BILL_CAPTURE_WHATSAPP === '1';
const WHATSAPP_NUMBER = process.env.NEXT_PUBLIC_BILL_WHATSAPP_NUMBER || '';

function WhatsAppSenders() {
  const [phones, setPhones] = useState<string[]>([]);
  const [phone, setPhone] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    const tenant = await currentTenantId();
    const { data } = await getSupabase().schema('accounting').from('bill_capture_whatsapp_senders').select('phone').eq('tenant_id', tenant);
    setPhones((data || []).map((r: any) => r.phone));
  }, []);
  useEffect(() => { load(); }, [load]);
  const add = () => run(async () => {
    try { await rpc('accounting', 'bill_capture_whatsapp_add', { p_phone: phone }); setPhone(''); await load(); toast.success('Number linked'); }
    catch (err: any) { toast.error(err.message); }
  });
  const remove = (p: string) => run(async () => {
    if (!(await confirmDialog(`Unlink +${p}? Bills sent from it will no longer arrive here.`))) return;
    try { await rpc('accounting', 'bill_capture_whatsapp_remove', { p_phone: p }); await load(); } catch (err: any) { toast.error(err.message); }
  });
  return (
    <div className="card">
      <strong>WhatsApp bills in</strong>
      <p className="muted">Link your team’s numbers, then send a photo or PDF{WHATSAPP_NUMBER ? <> to <code>{WHATSAPP_NUMBER}</code></> : ''} on WhatsApp. It lands here, already read.</p>
      {phones.length > 0 && <p>{phones.map((p) => <span key={p} style={{ marginRight: 12 }}>+{p} <button type="button" className="link always" disabled={busy} onClick={() => remove(p)} aria-label={`Remove +${p}`}>remove</button></span>)}</p>}
      <div className="actions">
        <input value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="+44 7700 900123" aria-label="WhatsApp number" />
        <button type="button" className="ghost" disabled={busy || !phone} onClick={add}>Link number</button>
      </div>
    </div>
  );
}

const n = (v: unknown) => (v === '' || v === null || v === undefined || !Number.isFinite(Number(v)) ? null : Number(v));
const amountOf = (v: number | null, currency?: string | null) => {
  if (v === null || v === undefined) return '—';
  try { return money(v, currency || undefined); } catch { return `${v} ${currency || ''}`; }
};

function Inbox() {
  const [tab, setTab] = useState<Status | 'all'>('all');
  const [items, setItems] = useState<Item[] | null>(null);
  const [counts, setCounts] = useState<Record<string, number>>({});
  const [openId, setOpenId] = useState<string | null>(null);
  const [error, setError] = useState('');
  const [token, setToken] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const input = useRef<HTMLInputElement>(null);
  const camera = useRef<HTMLInputElement>(null);
  const [kinds, setKinds] = useState<Record<string, string>>({});

  const load = useCallback(async () => {
    try {
      const data = await rpc<{ counts: Record<string, number>; items: Item[] }>('accounting', 'bill_capture_list', { p_status: tab === 'all' ? null : tab });
      setItems(data.items || []);
      setCounts(data.counts || {});
      setError('');
      const ids = (data.items || []).map((i) => i.id);
      if (ids.length) {
        const { data: k } = await getSupabase().schema('accounting').from('bill_captures').select('id, kind').in('id', ids);
        setKinds(Object.fromEntries((k || []).map((r: any) => [r.id, r.kind])));
      }
    } catch (err: any) {
      setError(err.message);
      setItems([]);
    }
  }, [tab]);

  useEffect(() => { load(); }, [load]);
  useEffect(() => { rpc<{ token: string | null }>('accounting', 'bill_capture_inbox').then((d) => setToken(d.token)).catch(() => undefined); }, []);

  const extract = async (id: string) => {
    try {
      const r: any = await api.post(`/api/accounting/bill-captures/${id}/extract`, {});
      return r?.status as Status;
    } catch (err: any) {
      toast.error(err.message);
      return undefined;
    }
  };

  const upload = (files: FileList | null) => run(async () => {
    const list = Array.from(files || []);
    if (input.current) input.current.value = '';
    if (camera.current) camera.current.value = '';
    if (!list.length) return;
    const tenant = await currentTenantId();
    let added = 0;
    for (const file of list) {
      if (!TYPES.includes(file.type)) { toast.error(`${file.name}: only PDF, JPEG or PNG`); continue; }
      if (file.size > MAX) { toast.error(`${file.name} is over 10 MB`); continue; }
      const safe = file.name.replace(/[^A-Za-z0-9._-]+/g, '-').slice(-120) || 'bill';
      const path = `${tenant}/${crypto.randomUUID()}-${safe}`;
      const { error: upErr } = await getSupabase().storage.from('bill-inbox').upload(path, file, { contentType: file.type, upsert: false });
      if (upErr) { toast.error(`${file.name}: ${upErr.message}`); continue; }
      try {
        const created = await rpc<{ id: string }>('accounting', 'bill_capture_add', { p_path: path, p_name: file.name, p_source: 'upload' });
        added += 1;
        await load();
        await extract(created.id);
      } catch (err: any) {
        toast.error(`${file.name}: ${err.message}`);
      }
    }
    if (added) toast.success(added === 1 ? 'Bill added' : `${added} bills added`, { detail: 'Open each one to check what was read before creating the bill.' });
    await load();
  });

  const newToken = () => run(async () => {
    if (token && !(await confirmDialog('Make a new inbox address? The old one will stop working.'))) return;
    try {
      const d = await rpc<{ token: string }>('accounting', 'bill_capture_new_token');
      setToken(d.token);
      toast.success('Inbox address ready');
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  return (
    <div className="stack">
      <AccountingNav />
      <div className="page-head">
        <div>
          <h1>Bill inbox</h1>
          <p className="muted">Add supplier bills as PDFs or photos. AI reads the vendor, dates, lines and totals, matches the vendor and purchase order, and warns you about duplicates. You check it, then create the bill.</p>
        </div>
        <div className="actions">
          <Link href="/dashboard/accounting/bills" className="button ghost">Bills</Link>
          <button type="button" className="primary" disabled={busy} onClick={() => input.current?.click()}>{busy ? 'Adding…' : 'Add bills'}</button>
          <button type="button" className="ghost" disabled={busy} onClick={() => camera.current?.click()}>Take a photo</button>
          <input ref={input} type="file" accept="application/pdf,image/jpeg,image/png" multiple hidden onChange={(e) => upload(e.target.files)} />
          <input ref={camera} type="file" accept="image/jpeg,image/png" capture="environment" hidden onChange={(e) => upload(e.target.files)} />
        </div>
      </div>

      <ReadyToPost reloadKey={items} onPosted={load} />

      <div
        className="card"
        onDragOver={(e) => e.preventDefault()}
        onDrop={(e) => { e.preventDefault(); upload(e.dataTransfer.files); }}
        style={{ borderStyle: 'dashed', textAlign: 'center', padding: 20 }}
      >
        <p className="muted" style={{ margin: 0 }}>Drop PDF, JPEG or PNG files here (up to 10 MB each)</p>
      </div>

      <div className="card">
        <strong>Email bills in</strong>
        {token
          ? (INBOUND_DOMAIN
            ? <p className="muted">Forward bills and receipts to <code>{token}@{INBOUND_DOMAIN}</code>. Each PDF or photo attached is read and waits here for you to confirm.</p>
            : <p className="muted">Your inbox code is <code>{token}</code>. Forwarding to an email address with this code (for example bills+{token}@your-mail-domain) will add bills here once email receiving is set up for your account.</p>)
          : <p className="muted">Get your own address that you (or suppliers) can forward bills and receipts to.</p>}
        <button type="button" className="ghost" disabled={busy} onClick={newToken}>{token ? 'Make a new address' : 'Get an inbox address'}</button>
      </div>

      {WHATSAPP && <WhatsAppSenders />}

      {((counts.needs_review || 0) > 0 || (counts.new || 0) > 0) && (
        <div className={`card ${kit.attention}`} role="note" aria-label="Needs attention">
          <strong>Needs attention</strong>
          <ul>
            {(counts.needs_review || 0) > 0 && <li>{counts.needs_review} bill{counts.needs_review === 1 ? '' : 's'} need a check before they can be created <button type="button" className="small ghost" onClick={() => setTab('needs_review')}>Show them</button></li>}
            {(counts.new || 0) > 0 && <li>{counts.new} bill{counts.new === 1 ? ' has' : 's have'} not been read yet <button type="button" className="small ghost" onClick={() => setTab('new')}>Show them</button></li>}
          </ul>
        </div>
      )}

      <Segmented label="Show bills" size="sm" value={tab} onChange={setTab}
        options={TABS.map((t) => ({ value: t, label: `${t === 'all' ? 'All' : LABEL[t]}${t !== 'all' && counts[t] ? ` (${counts[t]})` : ''}` }))} />

      {error && <ErrorNotice message={error} onRetry={load} />}
      {!items ? <SkeletonTable rows={6} columns={6} /> : !items.length ? (
        <div className="card">{tab === 'all'
          ? <EmptyState icon="inbox" title="Nothing here yet" line="Add a bill to get started." action={{ label: 'Add bills', onClick: () => input.current?.click() }} />
          : <EmptyState icon="search" title={`No bills marked ${LABEL[tab as Status].toLowerCase()}`} line="Try another status." action={{ label: 'Show all', onClick: () => setTab('all') }} />}</div>
      ) : (
        <div className="card table-wrap" aria-live="polite">
          <table className={kit.collapse}>
            <thead><tr><th>Document</th><th>Vendor</th><th className={kit.lo}>Number</th><th className={kit.lo}>Date</th><th className="num">Total</th><th>Status</th></tr></thead>
            <tbody>
              {items.map((i) => (
                <tr key={i.id}>
                  <td><button type="button" className="link always" onClick={() => setOpenId(i.id)}>{i.file_name}</button>{i.source !== 'upload' && <span className="muted"> · {i.source}</span>}{kinds[i.id] === 'expense' && <span className="muted"> · expense</span>}</td>
                  <td>{i.vendor_name ? <NameWithAvatar name={i.vendor_name} /> : <span className="muted">Not read</span>}{i.vendor_name && !i.vendor_matched && <span className="muted"> (new?)</span>}</td>
                  <td className={kit.lo}>{i.bill_number || '—'}</td>
                  <td className={kit.lo}>{i.bill_date ? formatDate(i.bill_date) : '—'}</td>
                  <td className="num">{amountOf(i.total, i.currency)}</td>
                  <td>{LABEL[i.status]}{i.duplicate && i.status !== 'created' && i.status !== 'rejected' && <FieldError> · possible duplicate</FieldError>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {openId && <Review id={openId} onClose={() => { setOpenId(null); load(); }} onExtract={extract} />}
    </div>
  );
}

function Review({ id, onClose, onExtract }: { id: string; onClose: () => void; onExtract: (id: string) => Promise<Status | undefined> }) {
  const [d, setD] = useState<Detail | null>(null);
  const [fields, setFields] = useState<Fields>({ lines: [] });
  const [vendorId, setVendorId] = useState('');
  const [poId, setPoId] = useState('');
  const [accountId, setAccountId] = useState('');
  const [url, setUrl] = useState('');
  const [vendors, setVendors] = useState<Vendor[]>([]);
  const [accounts, setAccounts] = useState<Account[]>([]);
  const [taxRates, setTaxRates] = useState<TaxRate[]>([]);
  const [error, setError] = useState('');
  const [kind, setKind] = useState<'bill' | 'expense'>('bill');
  const { busy, run } = useSubmit();

  const apply = (x: Detail) => {
    setD(x);
    setFields({ ...x.fields, lines: Array.isArray(x.fields?.lines) ? x.fields.lines : [] });
    setVendorId(x.vendor_id || '');
    setPoId(x.po_id || '');
    setAccountId(x.account_id || '');
  };

  const load = useCallback(async () => {
    try {
      const x = await rpc<Detail>('accounting', 'bill_capture_get', { p_capture: id });
      apply(x);
      const { data: k } = await getSupabase().schema('accounting').from('bill_captures').select('kind').eq('id', id).maybeSingle();
      if (k?.kind === 'expense' || k?.kind === 'bill') setKind(k.kind);
      const { data } = await getSupabase().storage.from('bill-inbox').createSignedUrl(x.storage_path, 600);
      setUrl(data?.signedUrl || '');
    } catch (err: any) {
      setError(err.message);
    }
  }, [id]);

  useEffect(() => { load(); }, [load]);
  useEffect(() => {
    Promise.all([
      api.get('/api/accounting/vendors').catch(() => []),
      api.get('/api/accounting/accounts').catch(() => []),
      api.get('/api/accounting/tax-rates').catch(() => [])
    ]).then(([v, a, t]: any[]) => {
      setVendors((v || []).filter((x: any) => x.is_active !== false));
      setAccounts((a || []).filter((x: any) => x.type === 'expense' || x.type === 'asset' || x.type === 'cost_of_sales' || x.type === 'cogs'));
      setTaxRates((t || []).filter((x: any) => x.is_active !== false));
    });
  }, []);

  const open = d && d.status !== 'created' && d.status !== 'rejected';
  const set = (k: keyof Fields, v: unknown) => setFields((f) => ({ ...f, [k]: v }));
  const setLine = (i: number, k: keyof Line, v: unknown) => setFields((f) => ({ ...f, lines: f.lines.map((l, j) => (j === i ? { ...l, [k]: v } : l)) }));
  const unsure = (k: string) => d && typeof d.confidence?.[k] === 'number' && d.confidence[k] < 0.7;
  const flag = (k: string) => (unsure(k) ? { outline: '2px solid var(--warning)' } : undefined);

  // The tax rate whose percentage best matches the tax printed on the line
  const guessRate = (l: Line) => {
    if (l.tax_rate_id !== undefined) return l.tax_rate_id || '';
    const amt = n(l.amount); const tax = n(l.tax);
    if (!amt || !tax) return '';
    const pct = (tax / amt) * 100;
    const best = taxRates.reduce<TaxRate | null>((b, r) => (Math.abs(Number(r.rate) - pct) < Math.abs(Number(b?.rate ?? 1e9) - pct) ? r : b), null);
    return best && Math.abs(Number(best.rate) - pct) <= 0.6 ? best.id : '';
  };

  const save = () => run(async () => {
    try {
      const x = await rpc<Detail>('accounting', 'bill_capture_update', {
        p_capture: id, p_fields: fields, p_vendor: vendorId || null, p_po: poId || null, p_account: accountId || null
      });
      apply(x);
      toast.success('Saved');
    } catch (err: any) {
      setError(err.message);
    }
  });

  const reread = () => run(async () => {
    await onExtract(id);
    await load();
  });

  const create = () => run(async () => {
    setError('');
    if (!vendorId) { setError('Choose the vendor first.'); return; }
    const lines = fields.lines.filter((l) => n(l.amount) !== null && Number(l.amount) > 0).map((l) => ({
      description: l.description || null,
      account_id: l.account_id || accountId,
      amount: Number(l.amount),
      tax_rate_id: guessRate(l) || null
    }));
    if (!lines.length && n(fields.total)) {
      lines.push({ description: fields.vendor_name || 'Bill', account_id: accountId, amount: Number(fields.total), tax_rate_id: null });
    }
    if (!lines.length) { setError('Add at least one line with an amount.'); return; }
    if (lines.some((l) => !l.account_id)) { setError('Choose an expense account for every line (or a default account).'); return; }
    if (d?.duplicate && !(await confirmDialog(`${d.duplicate.reason} Create it anyway?`))) return;
    try {
      // Saves the reviewed fields first, so the inbox keeps what was sent
      await rpc('accounting', 'bill_capture_update', { p_capture: id, p_fields: fields, p_vendor: vendorId, p_po: poId || null, p_account: accountId || null });
      // The normal bill save, so approvals and the purchase order match run as for any bill
      const bill: any = await api.post('/api/accounting/bills', {
        vendor_id: vendorId,
        vendor_ref: fields.bill_number || null,
        bill_date: fields.bill_date || undefined,
        due_date: fields.due_date || null,
        currency: fields.currency || undefined,
        notes: `From the bill inbox: ${d?.file_name || 'document'}`,
        line_items: lines
      });
      const linked = await rpc<{ bill_number: string }>('accounting', 'bill_capture_link_bill', { p_capture: id, p_bill: bill.id });
      toast.success(`${linked.bill_number || bill.bill_number} created`, { detail: 'It is a draft. Approve it on the Bills page when it is ready to pay.' });
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const changeKind = (k: 'bill' | 'expense') => run(async () => {
    try { await rpc('accounting', 'bill_capture_set_kind', { p_capture: id, p_kind: k }); setKind(k); } catch (err: any) { setError(err.message); }
  });

  // A receipt that was already paid: one expense for the total, filed with the document
  const createExpense = () => run(async () => {
    setError('');
    const total = n(fields.total) ?? (fields.lines.reduce((s, l) => s + (n(l.amount) || 0) + (n(l.tax) || 0), 0) || null);
    if (!total || total <= 0) { setError('Enter the total first.'); return; }
    if (d?.duplicate && !(await confirmDialog(`${d.duplicate.reason} Create it anyway?`))) return;
    try {
      await rpc('accounting', 'bill_capture_update', { p_capture: id, p_fields: fields, p_vendor: vendorId || null, p_po: null, p_account: accountId || null });
      const desc = [fields.vendor_name, fields.bill_number && `#${fields.bill_number}`, fields.currency].filter(Boolean).join(' ');
      const expense: any = await api.post('/api/accounting/expenses', {
        amount: total,
        category: fields.expense_category || null,
        description: `${desc || 'Receipt'} (from the bill inbox: ${d?.file_name || 'document'})`.slice(0, 500),
        expense_date: fields.bill_date || undefined,
        account_id: accountId || null
      });
      await rpc('accounting', 'bill_capture_link_expense', { p_capture: id, p_expense: expense.id });
      toast.success('Expense filed', { detail: 'The receipt stays attached in the bill inbox.' });
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const reject = () => run(async () => {
    const reason = window.prompt('Why reject this document? (optional)');
    if (reason === null) return;
    try {
      await rpc('accounting', 'bill_capture_reject', { p_capture: id, p_reason: reason });
      toast.success('Rejected');
      onClose();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const reopen = () => run(async () => {
    try {
      apply(await rpc<Detail>('accounting', 'bill_capture_reopen', { p_capture: id }));
    } catch (err: any) {
      setError(err.message);
    }
  });

  const pos = d?.purchase_orders.filter((p) => !vendorId || p.vendor_id === vendorId) || [];
  const lineSum = fields.lines.reduce((s, l) => s + (n(l.amount) || 0) + (n(l.tax) || 0), 0);

  return (
    <div className="stack card" style={{ position: 'fixed', inset: 16, zIndex: 50, overflow: 'auto', background: 'var(--surface)' }} role="dialog" aria-label="Review bill">
      <div className="page-head">
        <div>
          <h2>{d?.file_name || 'Bill'}</h2>
          {d && <p className="muted">{LABEL[d.status]}{d.bill_number ? ` · ${d.bill_number}` : ''}{d.reject_reason ? ` · ${d.reject_reason}` : ''}</p>}
        </div>
        <div className="actions"><button type="button" className="ghost" onClick={onClose}>Close</button></div>
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!d ? <SkeletonTable rows={6} columns={2} /> : (
        <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 16 }}>
          <div style={{ minHeight: 480 }}>
            {!url ? <p className="muted">Loading the document…</p>
              : d.mime_type === 'application/pdf'
                ? <iframe title={d.file_name} src={url} style={{ width: '100%', height: '75vh', border: 0 }} />
                : <img src={url} alt={d.file_name} style={{ maxWidth: '100%' }} />}
          </div>

          <div className="stack">
            {d.review_notes.length > 0 && open && (
              <div className="card">
                <strong>Please check</strong>
                <ul>{d.review_notes.map((r) => <li key={r}>{r}</li>)}</ul>
                {d.duplicate?.bill && <p className="muted">Existing bill: <Link href="/dashboard/accounting/bills">{d.duplicate.bill.bill_number}</Link>{d.duplicate.bill.vendor_ref ? ` (${d.duplicate.bill.vendor_ref})` : ''}, {formatDate(d.duplicate.bill.bill_date)}, {amountOf(d.duplicate.bill.amount, d.duplicate.bill.currency)}</p>}
                {d.duplicate?.capture && <p className="muted">Also in the inbox: {d.duplicate.capture.file_name}</p>}
              </div>
            )}
            {d.status === 'new' && <p className="muted">This document hasn’t been read yet.</p>}
            {open && (
              <div className="actions" role="radiogroup" aria-label="File as">
                <span className="muted">File as</span>
                <button type="button" role="radio" aria-checked={kind === 'bill'} className={kind === 'bill' ? 'primary' : 'ghost'} disabled={busy} onClick={() => changeKind('bill')}>Supplier bill (to pay)</button>
                <button type="button" role="radio" aria-checked={kind === 'expense'} className={kind === 'expense' ? 'primary' : 'ghost'} disabled={busy} onClick={() => changeKind('expense')}>Expense (already paid)</button>
              </div>
            )}

            <fieldset disabled={!open || busy} className="stack" style={{ border: 0, padding: 0 }}>
              <label>Vendor
                <select value={vendorId} onChange={(e) => setVendorId(e.target.value)} style={!vendorId ? { outline: '2px solid var(--warning)' } : undefined}>
                  <option value="">Choose a vendor…</option>
                  {vendors.map((v) => <option key={v.id} value={v.id}>{v.name}</option>)}
                </select>
              </label>
              <p className="muted">Read as “{fields.vendor_name || '—'}”{d.vendor_score !== null && d.vendor_score < 1 ? ` (similar name match)` : ''}.{' '}
                {!vendorId && d.vendor_suggestions.length > 0 && <>Close matches: {d.vendor_suggestions.map((s) => <button key={s.id} type="button" className="link always" onClick={() => setVendorId(s.id)}>{s.name} </button>)}</>}
                {!vendorId && <Link href="/dashboard/accounting/vendors">Add a vendor</Link>}
              </p>
              <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))', gap: 8 }}>
                <label>Vendor name on bill<input value={fields.vendor_name || ''} onChange={(e) => set('vendor_name', e.target.value)} style={flag('vendor_name')} /></label>
                <label>Vendor tax number<input value={fields.vendor_tax_id || ''} onChange={(e) => set('vendor_tax_id', e.target.value)} style={flag('vendor_tax_id')} /></label>
                <label>Bill number<input value={fields.bill_number || ''} onChange={(e) => set('bill_number', e.target.value)} style={flag('bill_number')} /></label>
                <label>Bill date<input type="date" value={fields.bill_date || ''} onChange={(e) => set('bill_date', e.target.value || null)} style={flag('bill_date')} /></label>
                <label>Due date<input type="date" value={fields.due_date || ''} onChange={(e) => set('due_date', e.target.value || null)} style={flag('due_date')} /></label>
                <label>Currency<input value={fields.currency || ''} maxLength={3} onChange={(e) => set('currency', e.target.value.toUpperCase() || null)} style={flag('currency')} /></label>
                <label>Total<input type="number" step="0.01" value={fields.total ?? ''} onChange={(e) => set('total', n(e.target.value))} style={flag('total')} /></label>
                <label>PO number on bill<input value={fields.po_number || ''} onChange={(e) => set('po_number', e.target.value)} /></label>
              </div>
              <label>Purchase order
                <select value={poId} onChange={(e) => setPoId(e.target.value)}>
                  <option value="">No purchase order</option>
                  {pos.map((p) => <option key={p.id} value={p.id}>{p.po_number} · {amountOf(p.amount, fields.currency)}</option>)}
                </select>
              </label>
              <label>Default expense account
                <select value={accountId} onChange={(e) => setAccountId(e.target.value)}>
                  <option value="">Choose an account…</option>
                  {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                </select>
              </label>

              <div className="table-wrap">
                <table>
                  <thead><tr><th>Description</th><th className="num">Qty</th><th className="num">Unit price</th><th className="num">Amount</th><th className="num">Tax</th><th>Tax rate</th><th>Account</th><th /></tr></thead>
                  <tbody>
                    {fields.lines.map((l, i) => (
                      <tr key={i}>
                        <td><input value={l.description || ''} onChange={(e) => setLine(i, 'description', e.target.value)} style={flag('lines')} /></td>
                        <td><input type="number" step="any" value={l.quantity ?? ''} onChange={(e) => setLine(i, 'quantity', n(e.target.value))} style={{ width: 70 }} /></td>
                        <td><input type="number" step="0.01" value={l.unit_price ?? ''} onChange={(e) => setLine(i, 'unit_price', n(e.target.value))} style={{ width: 90 }} /></td>
                        <td><input type="number" step="0.01" value={l.amount ?? ''} onChange={(e) => setLine(i, 'amount', n(e.target.value))} style={{ width: 100 }} /></td>
                        <td><input type="number" step="0.01" value={l.tax ?? ''} onChange={(e) => setLine(i, 'tax', n(e.target.value))} style={{ width: 80 }} /></td>
                        <td>
                          <select value={guessRate(l)} onChange={(e) => setLine(i, 'tax_rate_id', e.target.value)}>
                            <option value="">No tax</option>
                            {taxRates.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
                          </select>
                        </td>
                        <td>
                          <select value={l.account_id || ''} onChange={(e) => setLine(i, 'account_id', e.target.value || null)}>
                            <option value="">Default</option>
                            {accounts.map((a) => <option key={a.id} value={a.id}>{a.code} {a.name}</option>)}
                          </select>
                        </td>
                        <td><button type="button" className="ghost" aria-label="Remove line" onClick={() => setFields((f) => ({ ...f, lines: f.lines.filter((_, j) => j !== i) }))}>×</button></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
              <div className="actions">
                <button type="button" className="ghost" onClick={() => setFields((f) => ({ ...f, lines: [...f.lines, { description: '', quantity: 1, unit_price: null, tax: null, amount: null }] }))}>Add line</button>
                <span className="muted">Lines plus tax: {amountOf(Math.round(lineSum * 100) / 100, fields.currency)}{n(fields.total) !== null && Math.abs(lineSum - Number(fields.total)) > 0.05 ? ` · total on bill ${amountOf(Number(fields.total), fields.currency)}` : ''}</span>
              </div>
            </fieldset>

            <div className="actions">
              {open && kind === 'bill' && <button type="button" className="primary" disabled={busy} onClick={create}>{busy ? 'Working…' : 'Create bill'}</button>}
              {open && kind === 'expense' && <button type="button" className="primary" disabled={busy} onClick={createExpense}>{busy ? 'Working…' : 'Create expense'}</button>}
              {open && <button type="button" className="ghost" disabled={busy} onClick={save}>Save changes</button>}
              {open && <button type="button" className="ghost" disabled={busy} onClick={reread}>{d.status === 'new' ? 'Read with AI' : 'Read again'}</button>}
              {open && <button type="button" className="ghost" disabled={busy} onClick={reject}>Reject</button>}
              {d.status === 'rejected' && <button type="button" className="ghost" disabled={busy} onClick={reopen}>Put back in the inbox</button>}
              {d.status === 'created' && <Link href={kind === 'expense' ? '/dashboard/accounting' : '/dashboard/accounting/bills'} className="button ghost">{kind === 'expense' ? 'Go to expenses' : 'Go to bills'}</Link>}
            </div>
          </div>
        </div>
      )}
    </div>
  );
}

// Snap & Post (migration 5302): bills the reader is sure about (vendor matched, account found, no duplicate,
// nothing to review) can be posted together. Each goes through the normal bill save, so approvals still run.
type Ready = { id: string; file_name: string; vendor_id: string; vendor_name: string; bill_number: string | null; bill_date: string | null;
  due_date: string | null; currency: string | null; total: number; account_id: string; po_id: string | null; fields: any };

function ReadyToPost({ reloadKey, onPosted }: { reloadKey: unknown; onPosted: () => void }) {
  const [ready, setReady] = useState<Ready[]>([]);
  const [posting, setPosting] = useState(false);
  useEffect(() => {
    rpc<{ items: Ready[] }>('accounting', 'bill_capture_ready').then((d) => setReady(d.items || [])).catch(() => setReady([]));
  }, [reloadKey]);
  if (!ready.length) return null;

  const postAll = async () => {
    if (!(await confirmDialog(`Post ${ready.length} bill${ready.length === 1 ? '' : 's'} as drafts? They still go through bill approval before payment.`))) return;
    setPosting(true);
    let done = 0;
    const failed: string[] = [];
    for (const r of ready) {
      try {
        const bill: any = await api.post('/api/accounting/bills', {
          vendor_id: r.vendor_id,
          vendor_ref: r.bill_number || null,
          bill_date: r.bill_date || undefined,
          due_date: r.due_date || null,
          currency: r.currency || undefined,
          notes: `From the bill inbox: ${r.file_name}`,
          line_items: [{ description: r.vendor_name, account_id: r.account_id, amount: Number(r.total), tax_rate_id: null }]
        });
        await rpc('accounting', 'bill_capture_link_bill', { p_capture: r.id, p_bill: bill.id });
        done += 1;
      } catch (err: any) {
        failed.push(`${r.vendor_name}: ${err.message}`);
      }
    }
    setPosting(false);
    if (done) toast.success(`${done} bill${done === 1 ? '' : 's'} posted`, { detail: 'They are drafts. Approve them on the Bills page.' });
    if (failed.length) toast.error(`${failed.length} not posted`, { detail: failed.slice(0, 3).join('; ') });
    onPosted();
  };

  const currencies = new Set(ready.map((r) => r.currency || ''));
  const total = currencies.size === 1 ? amountOf(ready.reduce((s, r) => s + Number(r.total || 0), 0), ready[0].currency) : null;
  return (
    <section className="card" aria-label="Ready to post" style={{ display: 'flex', gap: 12, alignItems: 'center', justifyContent: 'space-between', flexWrap: 'wrap' }}>
      <div>
        <strong>{ready.length} bill{ready.length === 1 ? '' : 's'} ready to post</strong>
        <p className="muted" style={{ margin: 0 }}>Vendor and account matched, no duplicates, nothing to check. {ready.slice(0, 3).map((r) => r.vendor_name).join(', ')}{ready.length > 3 ? '…' : ''}{total ? ` (total ${total})` : ''}</p>
      </div>
      <button type="button" className="primary" disabled={posting} onClick={postAll}>{posting ? 'Posting…' : 'Post all'}</button>
    </section>
  );
}
