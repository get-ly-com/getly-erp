import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { partnerPost } from '@/lib/partnerApi';
import type { Option } from '@/lib/spend';
import useSubmit from '@/lib/useSubmit';

// Issues a virtual card on the company's Stripe Issuing account for one employee
export default function IssueCardModal({ employees, onClose, onIssued }: { employees: Option[]; onClose: () => void; onIssued: () => void }) {
  const [policies, setPolicies] = useState<{ id: string; name: string; category: string | null }[]>([]);
  const [connected, setConnected] = useState<boolean | null>(null);
  const [form, setForm] = useState({ employee: employees[0]?.id || '', name: '', policy: '', per_txn: '', monthly: '', line1: '', city: '', postal_code: '', country: '' });
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc<any>('spend', 'issuing_connector').then((d) => {
      setPolicies(d.policies || []);
      setConnected(!!d.connector?.has_secret && d.connector?.is_active);
    }).catch(() => setConnected(false));
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const out = await partnerPost('/api/spend/issuing', {
          action: 'issue', employee: form.employee, policy: form.policy || null, name: form.name,
          per_txn: form.per_txn || null, monthly: form.monthly || null,
          address: { line1: form.line1, city: form.city, postal_code: form.postal_code, country: form.country }
        });
        toast.success('Virtual card issued', { detail: `Ending ${out.last4}${out.mode === 'test' ? ' (test mode)' : ''}` });
        onIssued();
        onClose();
      } catch (err: any) { toast.error('The card wasn’t issued', { detail: err.message }); }
    });
  };

  return (
    <Modal title="Issue a virtual card" onClose={onClose}>
      {connected === false ? (
        <p className="muted">Connect your Stripe Issuing account first, in Spend, <a href="/dashboard/spend/issuing">Card issuing</a>.</p>
      ) : (
        <form onSubmit={submit}>
          <div className="form-grid">
            <label>Card holder
              <select required value={form.employee} onChange={(e) => setForm({ ...form, employee: e.target.value })}>
                {employees.map((e) => <option key={e.id} value={e.id}>{e.name}</option>)}
              </select>
            </label>
            <label>Card name<input required maxLength={60} placeholder="Travel card" value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
            <label>Spend policy (optional)
              <select value={form.policy} onChange={(e) => setForm({ ...form, policy: e.target.value })}>
                <option value="">No policy, any shop</option>
                {policies.map((p) => <option key={p.id} value={p.id}>{p.name}{p.category ? ` (${p.category})` : ''}</option>)}
              </select>
            </label>
            <label>Limit per purchase<input type="number" min="1" step="any" placeholder="From the policy" value={form.per_txn} onChange={(e) => setForm({ ...form, per_txn: e.target.value })} /></label>
            <label>Monthly limit<input type="number" min="1" step="any" value={form.monthly} onChange={(e) => setForm({ ...form, monthly: e.target.value })} /></label>
          </div>
          <p className="muted small">Stripe needs the card holder’s billing address the first time you issue them a card.</p>
          <div className="form-grid">
            <label>Street<input maxLength={200} value={form.line1} onChange={(e) => setForm({ ...form, line1: e.target.value })} /></label>
            <label>City<input maxLength={100} value={form.city} onChange={(e) => setForm({ ...form, city: e.target.value })} /></label>
            <label>Postcode<input maxLength={20} value={form.postal_code} onChange={(e) => setForm({ ...form, postal_code: e.target.value })} /></label>
            <label>Country (2 letters)<input maxLength={2} placeholder="US" value={form.country} onChange={(e) => setForm({ ...form, country: e.target.value.toUpperCase() })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={onClose}>Cancel</button>
            <button className="primary" disabled={busy || !connected || !form.employee}>Issue card</button>
          </div>
        </form>
      )}
    </Modal>
  );
}
