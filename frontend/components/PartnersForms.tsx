import { FormEvent, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Register a deal on a partner's behalf. Used from the partner list and the registrations page.
export function RegisterForm({ partner, partners, onClose, onSaved }: { partner?: any; partners?: any[]; onClose: () => void; onSaved: () => void }) {
  const [partnerId, setPartnerId] = useState(partner?.id || partners?.[0]?.id || '');
  const [form, setForm] = useState({ company_name: '', title: '', value: '', expected_close: '', contact_name: '', contact_email: '', contact_phone: '', notes: '' });
  const [error, setError] = useState('');
  const set = (key: string, value: string) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result: any = await rpc('market', 'register_deal', { p_partner: partnerId, p_data: form });
        if (result?.conflicts?.length) toast.info('Registered, with a possible clash', { detail: 'Check it on Deal registrations before approving' });
        else toast.success('Deal registered', { detail: 'It is waiting for approval' });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={partner ? `Register a deal for ${partner.name}` : 'Register a deal'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          {!partner && (
            <label style={{ gridColumn: '1 / -1' }}>Partner
              <select required value={partnerId} onChange={(e) => setPartnerId(e.target.value)}>
                {(partners || []).map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <label>Customer company<input required maxLength={200} value={form.company_name} onChange={(e) => set('company_name', e.target.value)} /></label>
          <label>What they want<input maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="For example: Coffee for 3 offices" /></label>
          <label>Expected value<input type="number" min="0" step="0.01" value={form.value} onChange={(e) => set('value', e.target.value)} /></label>
          <label>Expected close<input type="date" value={form.expected_close} onChange={(e) => set('expected_close', e.target.value)} /></label>
          <label>Contact name<input maxLength={160} value={form.contact_name} onChange={(e) => set('contact_name', e.target.value)} /></label>
          <label>Contact email<input type="email" maxLength={254} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} /></label>
          <label>Contact phone<input type="tel" maxLength={40} value={form.contact_phone} onChange={(e) => set('contact_phone', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !partnerId}>Register deal</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
