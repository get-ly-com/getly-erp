import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SignaturePad } from '@/components/WaiverSign';
import useSubmit from '@/lib/useSubmit';

// Name and drawn signature, for stock approvals and proof of delivery (migration 8960).
export default function SignatureModal({ title, line, action, onSign, onClose }: {
  title: string; line: string; action: string;
  onSign: (name: string, signature: string) => Promise<void>; onClose: () => void;
}) {
  const [name, setName] = useState('');
  const [signature, setSignature] = useState<string | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = (event: FormEvent) => {
    event.preventDefault();
    if (!signature) { setError('Draw the signature first.'); return; }
    run(async () => {
      try {
        await onSign(name.trim(), signature);
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted small">{line}</p>
        <label>Full name<input required minLength={2} maxLength={120} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <div style={{ marginTop: 12 }}><SignaturePad required onChange={setSignature} disabled={busy} /></div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : action}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
