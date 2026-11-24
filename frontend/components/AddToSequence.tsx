import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Small picker used on the contact page
export default function AddToSequence({ contactId, onClose }: { contactId: string; onClose: () => void }) {
  const [sequences, setSequences] = useState<any[] | null>(null);
  const [chosen, setChosen] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    rpc('crm', 'list_sequences').then((rows) => setSequences(rows.filter((s: any) => s.active))).catch((err) => setError(err.message));
  }, []);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('crm', 'enroll_in_sequence', { p_sequence: chosen, p_contacts: [contactId] });
        if (result.added) toast.success('Added to sequence');
        else toast.error(`Not added: ${result.skipped[0]?.reason || 'skipped'}`);
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="Add to sequence" onClose={onClose}>
      <form onSubmit={submit}>
        {sequences && sequences.length === 0 && <p className="muted">No sequences turned on yet. <Link href="/dashboard/crm/sequences">Make one</Link>.</p>}
        {sequences && sequences.length > 0 && (
          <label>Sequence
            <select required value={chosen} onChange={(e) => setChosen(e.target.value)}>
              <option value="">Choose a sequence</option>
              {sequences.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
            </select>
          </label>
        )}
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button className="primary" disabled={busy || !chosen} aria-busy={busy || undefined}>{busy ? 'Adding…' : 'Add'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
