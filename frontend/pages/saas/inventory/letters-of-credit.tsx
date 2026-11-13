import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import InventoryNav from '@/components/InventoryNav';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function LettersOfCredit() {
  return <AppShell><LcApp /></AppShell>;
}

const DEFAULT_DOCS = ['Commercial invoice', 'Packing list', 'Bill of lading or airway bill', 'Certificate of origin', 'Insurance certificate', 'Inspection certificate'];
const STATUS: Record<string, string> = { open: 'Open', presented: 'Documents presented', settled: 'Settled', expired: 'Expired', cancelled: 'Cancelled' };

function LcApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'lc_overview');
  const [editing, setEditing] = useState<any>(null);
  const [margin, setMargin] = useState<{ lc: any; release: boolean } | null>(null);

  const act = async (fn: string, params: Record<string, unknown>, done: string) => {
    try {
      await inv(fn, params);
      toast.success(done);
      reload();
    } catch (err: any) {
      toast.error('That didn’t save', { detail: err.message });
    }
  };

  const open = (data?.letters || []).filter((l: any) => ['open', 'presented'].includes(l.status));
  return (
    <div className="stack">
      <PageHead title="Letters of credit" line="Every LC with its bank, amount, expiry and document checklist, tied to the purchase or sales order it pays for.">
        <button className="primary" onClick={() => setEditing({})}>New letter of credit</button>
      </PageHead>
      <InventoryNav />
      {error && <p className="error">{error}</p>}
      {!data ? <SkeletonTable rows={4} columns={6} /> : data.letters.length === 0 ? (
        <EmptyState icon="inventory" title="No letters of credit yet" line="Add an LC when your bank opens one for an import, or when a buyer opens one for your export." action={{ label: 'New letter of credit', onClick: () => setEditing({}) }} />
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Open</span><b>{open.length}</b></div>
            <div className="card"><span className="muted small">Expiring in 30 days</span><b>{open.filter((l: any) => l.days_left <= 30).length}</b></div>
            <div className="card"><span className="muted small">Margin held by banks</span><b>{money(data.letters.filter((l: any) => l.margin_posted && !l.margin_released).reduce((s: number, l: any) => s + Number(l.margin_amount), 0))}</b></div>
          </div>
          <div className="card table-wrap">
            <table>
              <thead><tr><th>LC</th><th>Bank</th><th>Order</th><th className="num">Amount</th><th>Expiry</th><th>Documents</th><th>Margin</th><th>Status</th><th /></tr></thead>
              <tbody>
                {data.letters.map((l: any) => (
                  <tr key={l.id}>
                    <td>#{l.number} <span className="muted small">{l.direction === 'import' ? 'Import' : 'Export'}{l.counterparty ? ` · ${l.counterparty}` : ''}</span></td>
                    <td>{l.bank}{l.bank_ref && <span className="muted small" style={{ display: 'block' }}>{l.bank_ref}</span>}</td>
                    <td>{l.po_number || (l.order_number ? `Order #${l.order_number}` : <span className="muted">None</span>)}</td>
                    <td className="num">{money(l.amount, l.currency)}</td>
                    <td>{formatDate(l.expiry_date)} {['open', 'presented'].includes(l.status) && (
                      <span className={`badge ${l.days_left < 0 ? 'danger' : l.days_left <= 30 ? 'warn' : ''}`}>{l.days_left < 0 ? 'Past expiry' : `${l.days_left} days`}</span>)}</td>
                    <td>
                      <details>
                        <summary>{l.docs_done} of {l.docs_total} ready</summary>
                        {l.documents.map((d: any, i: number) => (
                          <label key={i} className="small" style={{ display: 'flex', gap: 6, alignItems: 'center' }}>
                            <input type="checkbox" style={{ width: 'auto' }} checked={d.done} disabled={l.status !== 'open'}
                              onChange={() => act('lc_toggle_document', { p_id: l.id, p_index: i }, d.done ? 'Unticked' : 'Ticked off')} />{d.name}
                          </label>
                        ))}
                      </details>
                    </td>
                    <td>{Number(l.margin_pct) ? `${l.margin_pct}%` : 'None'}{l.margin_posted && <span className="muted small" style={{ display: 'block' }}>{money(l.margin_amount)} {l.margin_released ? 'released' : 'held'}</span>}</td>
                    <td><span className="badge">{STATUS[l.status]}</span></td>
                    <td className="wrap">
                      <div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                        <button className="small" onClick={() => setEditing(l)}>Edit</button>
                        {l.status === 'open' && <button className="small" onClick={() => act('lc_set_status', { p_id: l.id, p_status: 'presented' }, 'Marked as presented to the bank')}>Present</button>}
                        {l.status === 'presented' && <button className="small" onClick={() => act('lc_set_status', { p_id: l.id, p_status: 'settled' }, 'Marked as settled')}>Settled</button>}
                        {data.can_post && Number(l.margin_pct) > 0 && !l.margin_posted && <button className="small" onClick={() => setMargin({ lc: l, release: false })}>Post margin</button>}
                        {data.can_post && l.margin_posted && !l.margin_released && <button className="small" onClick={() => setMargin({ lc: l, release: true })}>Release margin</button>}
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
      {editing && data && <LcForm lc={editing} data={data} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); reload(); }} />}
      {margin && data && <MarginModal lc={margin.lc} release={margin.release} accounts={data.cash_accounts} onClose={() => setMargin(null)} onDone={() => { setMargin(null); reload(); }} />}
    </div>
  );
}

function LcForm({ lc, data, onClose, onSaved }: { lc: any; data: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({
    direction: lc.direction || 'import', bank: lc.bank || '', bank_ref: lc.bank_ref || '', counterparty: lc.counterparty || '',
    amount: lc.amount ?? '', currency: lc.currency || data.base_currency, issue_date: lc.issue_date || today(), expiry_date: lc.expiry_date || '',
    latest_shipment: lc.latest_shipment || '', purchase_order_id: lc.purchase_order_id || '', sales_order_id: lc.sales_order_id || '',
    margin_pct: lc.margin_pct ?? '', notes: lc.notes || ''
  });
  const [docs, setDocs] = useState<any[]>(lc.documents || DEFAULT_DOCS.map((name) => ({ name, done: false })));
  const [newDoc, setNewDoc] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_lc', { p_id: lc.id || null, p_data: { ...f, documents: docs } });
        toast.success(lc.id ? 'Letter of credit saved' : 'Letter of credit added');
        onSaved();
      } catch (err: any) {
        toast.error('Could not save the letter of credit', { detail: err.message });
      }
    });
  };

  return (
    <Modal title={lc.id ? `Letter of credit #${lc.number}` : 'New letter of credit'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Kind<select value={f.direction} onChange={set('direction')}><option value="import">Import (we pay)</option><option value="export">Export (we get paid)</option></select></label>
          <label>Bank<input required value={f.bank} onChange={set('bank')} /></label>
          <label>Bank reference<input value={f.bank_ref} onChange={set('bank_ref')} /></label>
          <label>{f.direction === 'import' ? 'Beneficiary (supplier)' : 'Applicant (buyer)'}<input value={f.counterparty} onChange={set('counterparty')} /></label>
          <label>Amount<input required type="number" min="0.01" step="0.01" value={f.amount} onChange={set('amount')} /></label>
          <label>Currency<input maxLength={3} value={f.currency} onChange={set('currency')} /></label>
          <label>Issued<input type="date" value={f.issue_date} onChange={set('issue_date')} /></label>
          <label>Expires<input required type="date" value={f.expiry_date} onChange={set('expiry_date')} /></label>
          <label>Latest shipment date<input type="date" value={f.latest_shipment} onChange={set('latest_shipment')} /></label>
          <label>Cash margin %<input type="number" min="0" max="100" step="0.01" value={f.margin_pct} onChange={set('margin_pct')} disabled={lc.margin_posted} /></label>
          <label>Purchase order<select value={f.purchase_order_id} onChange={set('purchase_order_id')}><option value="">None</option>{data.purchase_orders.map((p: any) => <option key={p.id} value={p.id}>{p.label}</option>)}</select></label>
          <label>Sales order<select value={f.sales_order_id} onChange={set('sales_order_id')}><option value="">None</option>{data.sales_orders.map((o: any) => <option key={o.id} value={o.id}>{o.label}</option>)}</select></label>
        </div>
        <fieldset>
          <legend>Documents the bank needs</legend>
          {docs.map((d, i) => (
            <div key={i} style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
              <input type="checkbox" style={{ width: 'auto' }} aria-label={`${d.name} ready`} checked={d.done} onChange={() => setDocs(docs.map((x, j) => j === i ? { ...x, done: !x.done } : x))} />
              <span style={{ flex: 1 }}>{d.name}</span>
              <button type="button" className="small" onClick={() => setDocs(docs.filter((_, j) => j !== i))}>Remove</button>
            </div>
          ))}
          <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
            <input placeholder="Add a document, like a phytosanitary certificate" value={newDoc} onChange={(e) => setNewDoc(e.target.value)} />
            <button type="button" onClick={() => { if (newDoc.trim()) { setDocs([...docs, { name: newDoc.trim(), done: false }]); setNewDoc(''); } }}>Add</button>
          </div>
        </fieldset>
        <label>Notes<textarea rows={2} value={f.notes} onChange={set('notes')} /></label>
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function MarginModal({ lc, release, accounts, onClose, onDone }: { lc: any; release: boolean; accounts: any[]; onClose: () => void; onDone: () => void }) {
  const [account, setAccount] = useState(accounts[0]?.id || '');
  const [date, setDate] = useState(today());
  const { busy, run } = useSubmit();
  const amount = release ? Number(lc.margin_amount) : Math.round(Number(lc.amount) * Number(lc.margin_pct)) / 100;
  const post = () => run(async () => {
    try {
      await inv('lc_post_margin', { p_id: lc.id, p_cash_account: account, p_date: date, p_release: release });
      toast.success(release ? 'Margin released back to the bank account' : 'Margin posted', { detail: 'A journal entry is in Accounting' });
      onDone();
    } catch (err: any) {
      toast.error(release ? 'Could not release the margin' : 'Could not post the margin', { detail: err.message });
    }
  });
  return (
    <Modal title={release ? `Release margin on LC #${lc.number}` : `Post margin on LC #${lc.number}`} onClose={onClose}>
      <div className="stack">
        <p>{release
          ? <>This moves {money(amount)} from LC Margin Deposits back to the bank account.</>
          : <>This moves {money(amount, lc.currency)} ({lc.margin_pct}% of {money(lc.amount, lc.currency)}) out of the bank account into LC Margin Deposits, an asset account. Foreign amounts use your latest exchange rate.</>}</p>
        <div className="form-grid">
          <label>Bank account<select value={account} onChange={(e) => setAccount(e.target.value)}>{accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}</select></label>
          <label>Date<input type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button className="primary" disabled={busy || !account} onClick={post}>Yes, post the journal entry</button><button onClick={onClose}>Cancel</button></div>
      </div>
    </Modal>
  );
}
