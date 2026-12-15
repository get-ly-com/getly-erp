import { FormEvent, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { NameWithAvatar, PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import PettyCashControl from '@/components/PettyCashControl';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Segmented from '@/components/ui/Segmented';
import k from '@/styles/accounting.module.css';
import { Stat, useAccountingData, useAction } from '@/components/IndustryKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';

// Petty cash book: each cash box holds a float. Vouchers pay small expenses out of it with a receipt,
// top-ups refill it from the bank, and a cash count reconciles the box. Every movement posts to the ledger.
export default function PettyCash() {
  return <AppShell><PettyCashApp /></AppShell>;
}

const KIND: Record<string, string> = { opening: 'Opening float', topup: 'Top-up', voucher: 'Voucher', over_short: 'Count difference' };

function PettyCashApp() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const { data, error, reload } = useAccountingData<any>('petty_cash_overview');
  const { busy, act } = useAction(reload);
  const [boxId, setBoxId] = useState<string>('');
  const [newBox, setNewBox] = useState<any | null>(null);
  const [voucher, setVoucher] = useState<any | null>(null);
  const [topup, setTopup] = useState<any | null>(null);
  const [count, setCount] = useState<any | null>(null);
  const [filter, setFilter] = useState<string>('all');
  const [uploading, setUploading] = useState(false);

  if (!data) return <div className="stack"><AccountingNav />{error ? <ErrorNotice title="Petty cash didn’t load" message={error} onRetry={reload} /> : <SkeletonTable rows={5} columns={6} />}</div>;

  const box = data.boxes.find((b: any) => b.id === boxId) || data.boxes.find((b: any) => b.status === 'open') || data.boxes[0];
  const txns = box ? data.txns.filter((t: any) => t.box_id === box.id) : [];
  const shown = txns.filter((t: any) => filter === 'all' || (filter === 'no_receipt' ? t.kind === 'voucher' && !t.receipt_ref && !t.receipt_path : t.kind === filter));
  const counts = box ? data.counts.filter((c: any) => c.box_id === box.id) : [];
  const low = box && Number(box.balance) < Number(box.float_amount) * 0.25;

  const saveBox = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'petty_cash_box_save', { p_data: newBox }), 'Cash box opened').then((id) => { if (id) { setNewBox(null); setBoxId(id); } }); };
  const saveVoucher = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'petty_cash_voucher', { p_box: box.id, p_data: voucher }), 'Voucher posted').then((r) => r && setVoucher(null)); };
  const saveTopup = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'petty_cash_topup', { p_box: box.id, p_data: topup }), 'Box topped up').then((r) => r && setTopup(null)); };
  const saveCount = (e: FormEvent) => { e.preventDefault(); act(() => rpc('accounting', 'petty_cash_reconcile', { p_box: box.id, p_data: count }), 'Cash count saved').then((r) => r && setCount(null)); };

  const upload = async (file: File | undefined) => {
    if (!file) return;
    if (file.size > 10 * 1024 * 1024) { toast.error('That file is over 10 MB'); return; }
    setUploading(true);
    try {
      const tenant = await currentTenantId();
      const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '');
      const path = `${tenant}/${crypto.randomUUID()}.${ext}`;
      const { error: err } = await getSupabase().storage.from('petty-cash').upload(path, file, { contentType: file.type });
      if (err) throw err;
      setVoucher((v: any) => ({ ...v, receipt_path: path, receipt_name: file.name }));
    } catch (err: any) {
      toast.error('Could not upload the receipt', { detail: err.message });
    } finally { setUploading(false); }
  };
  const openReceipt = async (path: string) => {
    const { data: signed, error: err } = await getSupabase().storage.from('petty-cash').createSignedUrl(path, 300);
    if (err || !signed) { toast.error('Could not open the receipt', { detail: err?.message }); return; }
    window.open(signed.signedUrl, '_blank', 'noopener');
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Petty cash" line="Pay small expenses from a cash float, keep every receipt, top the box back up and count it to reconcile.">
        {data.is_manager && <button onClick={() => setNewBox({ name: '', float_amount: '', funding_account_id: data.funding_accounts[0]?.id || '', opened_on: today() })}>Open a cash box</button>}
        {box && box.status === 'open' && data.can_edit && <>
          <button onClick={() => setTopup({ txn_date: today(), amount: '', reference: '' })}>Top up</button>
          {data.is_manager && <button onClick={() => setCount({ counted_on: today(), counted_amount: '', note: '' })}>Count the cash</button>}
          <button className="primary" onClick={() => setVoucher({ txn_date: today(), amount: '', payee: '', description: '', expense_account_id: data.expense_accounts[0]?.id || '', receipt_ref: '' })}>Pay a voucher</button>
        </>}
      </PageHead>

      {account?.isManager && tenant && <PettyCashControl tenant={tenant} />}

      {data.boxes.length === 0 ? (
        <div className="card"><EmptyState icon="wallet" title="No cash box yet" line={data.is_manager ? 'Open a cash box with its float, and the opening cash is drawn from your bank account.' : 'Ask an owner or admin to open a cash box.'} /></div>
      ) : (
        <>
          {data.boxes.length > 1 && (
            <Segmented label="Cash box" value={box.id} onChange={(v: string) => setBoxId(v)}
              options={data.boxes.map((b: any) => ({ value: b.id, label: `${b.name}${b.status === 'closed' ? ' (closed)' : ''}` }))} />
          )}
          <div className="stats">
            <Stat label="Cash in the box (books)" value={money(box.balance)} line={`Float ${money(box.float_amount)}`} />
            <Stat label="To top back up" value={money(Math.max(0, box.float_amount - box.balance))} />
            <Stat label="Vouchers without a receipt" value={box.missing_receipts} />
            <Stat label="Last count" value={box.last_count ? formatDate(box.last_count.counted_on) : 'Never'} line={box.last_count ? (Number(box.last_count.difference) === 0 ? 'Balanced' : `Difference ${money(box.last_count.difference)}`) : undefined} />
          </div>
          <p className="muted small">{box.location ? `${box.location} · ` : ''}Custodian {box.custodian || 'not set'} · Ledger {box.account} · Funded from {box.funding_account}{box.voucher_limit ? ` · Up to ${money(box.voucher_limit)} per voucher` : ''}</p>

          {(low || box.missing_receipts > 0) && (
            <div className={`card ${k.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                {low && <li>The box is down to <b>{money(box.balance)}</b>. Top it up by {money(box.float_amount - box.balance)} to restore the float.</li>}
                {box.missing_receipts > 0 && <li><b>{box.missing_receipts}</b> {box.missing_receipts === 1 ? 'voucher has' : 'vouchers have'} no receipt. <button type="button" className="link" onClick={() => setFilter('no_receipt')}>Show them</button></li>}
              </ul>
            </div>
          )}

          <div className="report-filters">
            <Segmented label="Show" value={filter} onChange={setFilter} options={[
              { value: 'all', label: `All ${txns.length}` },
              { value: 'voucher', label: 'Vouchers' },
              { value: 'topup', label: 'Top-ups' },
              { value: 'no_receipt', label: 'No receipt' }
            ]} />
          </div>

          {shown.length === 0 ? <div className="card"><EmptyState compact icon="search" title="Nothing here" line="No entries match this filter." /></div> : (
            <div className="card table-wrap">
              <table>
                <thead><tr><th>No.</th><th>Date</th><th>Type</th><th>Paid to / description</th><th>Account</th><th>Receipt</th><th className="num">In</th><th className="num">Out</th></tr></thead>
                <tbody>
                  {shown.map((t: any) => (
                    <tr key={t.id}>
                      <td>{t.number}</td>
                      <td>{formatDate(t.txn_date)}</td>
                      <td>{KIND[t.kind]}</td>
                      <td className="wrap">{t.payee && <NameWithAvatar name={t.payee} />}<div className={t.payee ? 'muted small' : ''}>{t.description}</div></td>
                      <td className="wrap">{t.expense_account || <span className="muted">—</span>}</td>
                      <td>{t.receipt_path ? <button type="button" className="link" onClick={() => openReceipt(t.receipt_path)}>View scan</button>
                        : t.receipt_ref ? t.receipt_ref : t.kind === 'voucher' ? <span className="badge overdue" title={t.no_receipt_reason || ''}>No receipt</span> : <span className="muted">—</span>}</td>
                      <td className="num">{Number(t.amount) > 0 ? money(t.amount) : ''}</td>
                      <td className="num">{Number(t.amount) < 0 ? money(-t.amount) : ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          {counts.length > 0 && (
            <div className="card table-wrap">
              <h3>Cash counts</h3>
              <table>
                <thead><tr><th>Date</th><th className="num">Books</th><th className="num">Counted</th><th className="num">Difference</th><th>Note</th><th>By</th></tr></thead>
                <tbody>
                  {counts.map((c: any) => (
                    <tr key={c.id}>
                      <td>{formatDate(c.counted_on)}</td>
                      <td className="num">{money(c.book_balance)}</td>
                      <td className="num">{money(c.counted_amount)}</td>
                      <td className="num">{Number(c.difference) === 0 ? <span className="badge done">Balanced</span> : money(c.difference)}</td>
                      <td className="wrap">{c.note || <span className="muted">—</span>}</td>
                      <td>{c.counted_by || ''}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </>
      )}

      {newBox && (
        <form className="card" onSubmit={saveBox}>
          <h3>Open a cash box</h3>
          <div className="form-grid">
            <label>Name<input required maxLength={120} placeholder="Front desk" value={newBox.name} onChange={(e) => setNewBox({ ...newBox, name: e.target.value })} /></label>
            <label>Where it is kept<input maxLength={160} placeholder="Reception safe" value={newBox.location || ''} onChange={(e) => setNewBox({ ...newBox, location: e.target.value })} /></label>
            <label>Custodian
              <select value={newBox.custodian_id || ''} onChange={(e) => setNewBox({ ...newBox, custodian_id: e.target.value })}>
                <option value="">Not set</option>
                {data.employees.map((p: any) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
            <label>Float<input required type="number" min="0.01" step="0.01" value={newBox.float_amount} onChange={(e) => setNewBox({ ...newBox, float_amount: e.target.value })} /></label>
            <label>Most per voucher<input type="number" min="0.01" step="0.01" placeholder="No limit" value={newBox.voucher_limit || ''} onChange={(e) => setNewBox({ ...newBox, voucher_limit: e.target.value })} /></label>
            <label>Funded from
              <select required value={newBox.funding_account_id} onChange={(e) => setNewBox({ ...newBox, funding_account_id: e.target.value })}>
                {data.funding_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.label}</option>)}
              </select>
            </label>
            <label>Opened on<input type="date" max={today()} value={newBox.opened_on} onChange={(e) => setNewBox({ ...newBox, opened_on: e.target.value })} /></label>
          </div>
          <p className="muted small">A ledger account is created for the box and the float is posted from the funding account.</p>
          <div className="actions"><button type="button" onClick={() => setNewBox(null)}>Cancel</button><button className="primary" disabled={busy}>Open the box</button></div>
        </form>
      )}

      {voucher && (
        <form className="card" onSubmit={saveVoucher}>
          <h3>Pay a voucher from {box.name}</h3>
          <div className="form-grid">
            <label>Date<input type="date" required max={today()} value={voucher.txn_date} onChange={(e) => setVoucher({ ...voucher, txn_date: e.target.value })} /></label>
            <label>Amount<input required type="number" min="0.01" step="0.01" max={box.voucher_limit || box.balance} value={voucher.amount} onChange={(e) => setVoucher({ ...voucher, amount: e.target.value })} /></label>
            <label>Paid to<input maxLength={160} placeholder="Shop or person" value={voucher.payee} onChange={(e) => setVoucher({ ...voucher, payee: e.target.value })} /></label>
            <label>Expense account
              <select required value={voucher.expense_account_id} onChange={(e) => setVoucher({ ...voucher, expense_account_id: e.target.value })}>
                {data.expense_accounts.map((a: any) => <option key={a.id} value={a.id}>{a.label}</option>)}
              </select>
            </label>
            <label style={{ gridColumn: '1 / -1' }}>What it was for<input required maxLength={300} value={voucher.description} onChange={(e) => setVoucher({ ...voucher, description: e.target.value })} /></label>
            <label>Receipt number<input maxLength={80} value={voucher.receipt_ref} onChange={(e) => setVoucher({ ...voucher, receipt_ref: e.target.value })} /></label>
            <label>Receipt scan<input type="file" accept="image/*,application/pdf" disabled={uploading} onChange={(e) => upload(e.target.files?.[0])} />
              {voucher.receipt_path && <span className="muted small">Attached: {voucher.receipt_name}</span>}</label>
            {!voucher.receipt_ref && !voucher.receipt_path && (
              <label style={{ gridColumn: '1 / -1' }}>No receipt? Say why<input maxLength={300} value={voucher.no_receipt_reason || ''} onChange={(e) => setVoucher({ ...voucher, no_receipt_reason: e.target.value })} /></label>
            )}
          </div>
          <p className="muted small">Cash in the box: {money(box.balance)}. Posts debit the expense account and credit {box.account}.</p>
          <div className="actions"><button type="button" onClick={() => setVoucher(null)}>Cancel</button><button className="primary" disabled={busy || uploading}>Post the voucher</button></div>
        </form>
      )}

      {topup && (
        <form className="card" onSubmit={saveTopup}>
          <h3>Top up {box.name}</h3>
          <div className="form-grid">
            <label>Date<input type="date" required max={today()} value={topup.txn_date} onChange={(e) => setTopup({ ...topup, txn_date: e.target.value })} /></label>
            <label>Amount<input type="number" min="0.01" step="0.01" placeholder={`${(box.float_amount - box.balance).toFixed(2)} back to float`} value={topup.amount} onChange={(e) => setTopup({ ...topup, amount: e.target.value })} /></label>
            <label>Reference<input maxLength={80} placeholder="Withdrawal or cheque number" value={topup.reference} onChange={(e) => setTopup({ ...topup, reference: e.target.value })} /></label>
          </div>
          <p className="muted small">Leave the amount empty to top the box back up to its float, drawn from {box.funding_account}.</p>
          <div className="actions"><button type="button" onClick={() => setTopup(null)}>Cancel</button><button className="primary" disabled={busy}>Top up</button></div>
        </form>
      )}

      {count && (
        <form className="card" onSubmit={saveCount}>
          <h3>Count the cash in {box.name}</h3>
          <div className="form-grid">
            <label>Counted on<input type="date" required max={today()} value={count.counted_on} onChange={(e) => setCount({ ...count, counted_on: e.target.value })} /></label>
            <label>Cash counted<input required type="number" min="0" step="0.01" value={count.counted_amount} onChange={(e) => setCount({ ...count, counted_amount: e.target.value })} /></label>
            {count.counted_amount !== '' && Number(count.counted_amount) !== Number(box.balance) && (
              <label style={{ gridColumn: '1 / -1' }}>Why is it {Number(count.counted_amount) < Number(box.balance) ? 'short' : 'over'} by {money(Math.abs(Number(count.counted_amount) - Number(box.balance)))}?
                <input required maxLength={500} value={count.note} onChange={(e) => setCount({ ...count, note: e.target.value })} /></label>
            )}
          </div>
          <p className="muted small">The books say {money(box.balance)}. A difference posts to Cash Over and Short.</p>
          <div className="actions"><button type="button" onClick={() => setCount(null)}>Cancel</button><button className="primary" disabled={busy}>Save the count</button></div>
        </form>
      )}
    </div>
  );
}
