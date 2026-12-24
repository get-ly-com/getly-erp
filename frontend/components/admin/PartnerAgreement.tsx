import { useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { day } from '@/lib/partnerMoney';

type Props = { draft: string | null; published: { version: number; body: string; at: string } | null; onSave: (body: string, publish: boolean) => Promise<unknown> };

// Partners see only the published agreement. A published one never changes: a new text becomes a new version.
export default function PartnerAgreement({ draft, published, onSave }: Props) {
  const start = draft ?? published?.body ?? '';
  const [body, setBody] = useState(start);
  useEffect(() => setBody(start), [start]);
  const publish = async () => {
    if (await confirmDialog('Publish this agreement? Every partner will be asked to accept it. A published agreement can’t be changed, only replaced by a new one.', { confirmLabel: 'Publish' })) onSave(body, true);
  };
  return (
    <section>
      <h2>Partner agreement</h2>
      {published ? <p className="muted">Version {published.version} was published on {day(published.at)}.</p>
        : <p className="notice" role="status">Not published yet. Partners can’t accept it, so no leads are sent.</p>}
      <details>
        <summary>{published ? 'Read or replace it' : 'Read and edit the draft'}</summary>
        <label style={{ marginTop: 8 }}>Agreement<textarea rows={18} style={{ width: '100%' }} minLength={200} maxLength={60000} value={body} onChange={(e) => setBody(e.target.value)} /></label>
        <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
          <button type="button" disabled={body === start} onClick={() => onSave(body, false)}>Save draft</button>
          <button type="button" className="primary" disabled={body === published?.body} onClick={publish}>Publish</button>
        </div>
      </details>
    </section>
  );
}
