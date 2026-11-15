import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { today } from '@/lib/api';
import { rpc } from '@/lib/db';
import { cur, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';

// Sets up a draft revenue contract: who, one transaction price, and the obligations with their
// standalone selling prices. Nothing is allocated or posted until the contract is started.

type Ob = { name: string; ssp_id: string; quantity: string; stated_price: string; ssp_unit: string; recognition: 'point' | 'over_time'; start_date: string; months: string; satisfied_on: string };
const blank = (start: string): Ob => ({ name: '', ssp_id: '', quantity: '1', stated_price: '', ssp_unit: '', recognition: 'point', start_date: start, months: '12', satisfied_on: '' });

export default function RevenueContractForm({ data, row, onClose, onSaved }: {
  data: { base_currency?: string; customers: { id: string; name: string }[]; ssp: { id: string; name: string; currency?: string; price: number; recognition: string; months: number | null }[];
    clm_contracts?: { id: string; number: number; title: string }[] };
  row?: any; onClose: () => void; onSaved: (id: string) => void;
}) {
  const start = row?.contract?.start_date || today();
  const [form, setForm] = useState({
    name: row?.contract?.name || '', customer_id: row?.contract?.customer_id || '', currency: row?.contract?.currency || data.base_currency || 'USD',
    start_date: start, transaction_price: row?.contract?.transaction_price ?? '', contract_id: row?.contract?.contract_id || '', notes: row?.contract?.notes || ''
  });
  const [obs, setObs] = useState<Ob[]>(row?.obligations?.length ? row.obligations.map((o: any) => ({
    name: o.name, ssp_id: o.ssp_id || '', quantity: String(o.quantity), stated_price: String(o.stated_price), ssp_unit: String(o.ssp_unit),
    recognition: o.recognition, start_date: o.start_date || start, months: String(o.months || 12), satisfied_on: o.satisfied_on || ''
  })) : [blank(start)]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const setOb = (i: number, changes: Partial<Ob>) => setObs(obs.map((o, n) => (n === i ? { ...o, ...changes } : o)));
  const pickSsp = (i: number, id: string) => {
    const s = data.ssp.find((x) => x.id === id);
    setOb(i, s ? { ssp_id: id, name: obs[i].name || s.name, ssp_unit: String(s.price), recognition: s.recognition as Ob['recognition'], months: String(s.months || 12) } : { ssp_id: '' });
  };
  const sspTotal = obs.reduce((s, o) => s + Number(o.ssp_unit || 0) * Number(o.quantity || 0), 0);
  const stated = obs.reduce((s, o) => s + Number(o.stated_price || 0), 0);

  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      const id = await rpc<string>('revenue', 'save_revenue_contract', { p_id: row?.contract?.id || null, p_data: { ...form, obligations: obs } });
      toast.success(row ? 'Draft saved' : 'Contract drafted', { detail: 'Check the allocation, then start it.' });
      await onSaved(id);
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };

  return (
    <Modal title={row ? 'Change draft contract' : 'New revenue contract'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={200} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Cafe starter package" /></label>
          <label>Customer
            <select required value={form.customer_id} onChange={(e) => set('customer_id', e.target.value)}>
              <option value="">Choose a customer</option>
              {data.customers.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
            </select>
          </label>
          <label>Transaction price<input required type="number" min="0" step="0.01" value={form.transaction_price} onChange={(e) => set('transaction_price', e.target.value)} /></label>
          <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => set('currency', e.target.value.toUpperCase())} /></label>
          <label>Starts<input required type="date" value={form.start_date} onChange={(e) => set('start_date', e.target.value)} /></label>
          {data.clm_contracts && (
            <label>Signed contract
              <select value={form.contract_id} onChange={(e) => set('contract_id', e.target.value)}>
                <option value="">None</option>
                {data.clm_contracts.map((c) => <option key={c.id} value={c.id}>C-{String(c.number).padStart(4, '0')} {c.title}</option>)}
              </select>
            </label>
          )}
        </div>

        <h4 className={r.title} style={{ marginTop: 'var(--s-4)' }}>Performance obligations <span className="muted small">Each separate thing you promised</span></h4>
        <div className={r.lineGrid}>
          {obs.map((o, i) => (
            <div key={i} className={r.lineRow}>
              <label>What
                <input required maxLength={200} value={o.name} onChange={(e) => setOb(i, { name: e.target.value })} placeholder="Espresso machine" />
              </label>
              <label>Selling price list
                <select value={o.ssp_id} onChange={(e) => pickSsp(i, e.target.value)}>
                  <option value="">Type it in</option>
                  {data.ssp.filter((s) => !s.currency || s.currency === form.currency).map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
                </select>
              </label>
              <label>Quantity<input required type="number" min="0.01" step="0.01" value={o.quantity} onChange={(e) => setOb(i, { quantity: e.target.value })} /></label>
              <label>Standalone price each<input required type="number" min="0.01" step="0.01" value={o.ssp_unit} onChange={(e) => setOb(i, { ssp_unit: e.target.value })} /></label>
              <label>Price on contract<input type="number" min="0" step="0.01" value={o.stated_price} onChange={(e) => setOb(i, { stated_price: e.target.value })} /></label>
              <label>Earned
                <select value={o.recognition} onChange={(e) => setOb(i, { recognition: e.target.value as Ob['recognition'] })}>
                  <option value="point">When delivered</option>
                  <option value="over_time">Evenly, month by month</option>
                </select>
              </label>
              {o.recognition === 'over_time' ? (
                <>
                  <label>From<input required type="date" value={o.start_date} onChange={(e) => setOb(i, { start_date: e.target.value })} /></label>
                  <label>Months<input required type="number" min="1" max="120" value={o.months} onChange={(e) => setOb(i, { months: e.target.value })} /></label>
                </>
              ) : (
                <label>Delivered on<input type="date" value={o.satisfied_on} onChange={(e) => setOb(i, { satisfied_on: e.target.value })} /></label>
              )}
              <button type="button" aria-label="Remove obligation" disabled={obs.length === 1} onClick={() => setObs(obs.filter((_, n) => n !== i))}>×</button>
            </div>
          ))}
        </div>
        <button type="button" onClick={() => setObs([...obs, blank(form.start_date)])}>Add obligation</button>
        <p className="muted small">
          Standalone selling prices add up to {cur(sspTotal, form.currency)}{stated ? `; prices on the contract add up to ${cur(stated, form.currency)}` : ''}.
          The transaction price of {cur(form.transaction_price, form.currency)} is shared out in proportion to the standalone prices when you start the contract.
        </p>
        <label>Notes<textarea rows={2} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save draft</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
