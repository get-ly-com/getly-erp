import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/shop.module.css';

// Prescription form, used on the Pharmacy page and at the register
export default function NewPrescription({ drugs, customer, onClose, onSaved }: { drugs: any[]; customer?: any; onClose: () => void; onSaved: (rx: any) => void }) {
  const [who, setWho] = useState<any>(customer || null);
  const [query, setQuery] = useState('');
  const [found, setFound] = useState<any[]>([]);
  const [form, setForm] = useState({ prescriber: '', prescriber_reg: '', issued_on: new Date().toISOString().slice(0, 10), expires_on: '', note: '' });
  const [lines, setLines] = useState<any[]>([{ item_id: '', drug: '', dose: '', quantity: '1', repeats: '0' }]);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => {
    if (who) return undefined;
    const t = setTimeout(() => rpc<any[]>('commerce', 'find_customers', { p_search: query || null }).then(setFound).catch(() => setFound([])), 200);
    return () => clearTimeout(t);
  }, [query, who]);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const rx = await rpc('commerce', 'pharmacy_save_prescription', { p_data: { ...form, customer_id: who?.id, items: lines.filter((l) => l.item_id || l.drug.trim()) } });
        toast.success('Prescription saved');
        onSaved(rx);
      } catch (err: any) { setProblem(err.message); }
    });
  };
  const set = (i: number, patch: any) => setLines(lines.map((l, n) => (n === i ? { ...l, ...patch } : l)));
  return (
    <Modal title="New prescription" onClose={onClose}>
      <form onSubmit={submit} className="stack">
        {who ? (
          <p>For <strong>{who.name}</strong> {!customer && <button type="button" className="small ghost" onClick={() => setWho(null)}>Change</button>}</p>
        ) : (
          <div>
            <input type="search" autoFocus value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Find the customer by name or phone" aria-label="Find the customer" style={{ width: '100%' }} />
            <ul className={s.found}>{found.map((c) => <li key={c.id}><button type="button" className="always" onClick={() => setWho(c)}><span>{c.name}<span className="muted small"> {c.phone || c.email || ''}</span></span></button></li>)}</ul>
            <p className="muted small">New customers are added at the register or in Accounting, Customers.</p>
          </div>
        )}
        <div className="form-grid">
          <label>Prescriber<input required maxLength={200} value={form.prescriber} onChange={(e) => setForm({ ...form, prescriber: e.target.value })} placeholder="Dr name, clinic" /></label>
          <label>Registration number<input maxLength={80} value={form.prescriber_reg} onChange={(e) => setForm({ ...form, prescriber_reg: e.target.value })} /></label>
          <label>Issued<input type="date" required value={form.issued_on} onChange={(e) => setForm({ ...form, issued_on: e.target.value })} /></label>
          <label>Valid until<input type="date" value={form.expires_on} onChange={(e) => setForm({ ...form, expires_on: e.target.value })} /></label>
        </div>
        <h4 style={{ margin: 0 }}>Medicines</h4>
        {lines.map((l, i) => (
          <div key={i} className="form-grid">
            <label>Medicine
              <select value={l.item_id} onChange={(e) => set(i, { item_id: e.target.value })}>
                <option value="">Not stocked (type the name)</option>
                {drugs.map((d) => <option key={d.item_id} value={d.item_id}>{d.name}{d.strength ? ` ${d.strength}` : ''}</option>)}
              </select>
            </label>
            {!l.item_id && <label>Name<input maxLength={200} value={l.drug} onChange={(e) => set(i, { drug: e.target.value })} /></label>}
            <label>Dose<input maxLength={300} value={l.dose} onChange={(e) => set(i, { dose: e.target.value })} placeholder="1 tablet twice a day" /></label>
            <label>Quantity<input type="number" min={1} required value={l.quantity} onChange={(e) => set(i, { quantity: e.target.value })} /></label>
            <label>Repeats<input type="number" min={0} max={24} value={l.repeats} onChange={(e) => set(i, { repeats: e.target.value })} /></label>
          </div>
        ))}
        <div><button type="button" className="small" onClick={() => setLines([...lines, { item_id: '', drug: '', dose: '', quantity: '1', repeats: '0' }])}>Add another medicine</button></div>
        <label>Note<textarea maxLength={1000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy || !who}>Save prescription</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

