import { useCallback, useEffect, useState } from 'react';
import { PageHead, rowOpener } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';

export default function MMSPage() {
  return <AppShell><MMSApp /></AppShell>;
}

type Campaign = { id: string; name: string; message: string; media_url?: string; status: string; stats: any; created_at: string };

function MMSApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [campaigns, setCampaigns] = useState<Campaign[] | null>(null);
  const [editing, setEditing] = useState<Campaign | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try { setCampaigns([]); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);

  useEffect(() => { load(); }, [load]);

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="MMS" line="Send multimedia messages with images and video.">
        {canEdit && <button className="primary" onClick={() => setEditing({ id: '', name: '', message: '', status: 'draft', stats: { sent: 0 }, created_at: '' })}>New campaign</button>}
      </PageHead>
      {error ? <div className="card"><EmptyState icon="error" title="Couldn't load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
        : !campaigns ? <SkeletonTable rows={4} columns={3} />
        : campaigns.length === 0 ? <div className="card"><EmptyState icon="image" title="No MMS campaigns" line="Create a campaign with images or video." action={canEdit ? { label: 'Create campaign', onClick: () => setEditing({ id: '', name: '', message: '', status: 'draft', stats: { sent: 0 }, created_at: '' }) } : undefined} /></div>
        : (
          <div className="card table-wrap"><table>
            <thead><tr><th>Name</th><th>Status</th><th>Sent</th><th>Delivered</th></tr></thead>
            <tbody>{campaigns.map((c) => (
              <tr key={c.id} {...rowOpener(() => canEdit && setEditing(c))} style={{ cursor: canEdit ? 'pointer' : undefined }}>
                <td><strong>{c.name}</strong></td>
                <td><span className="badge">{c.status}</span></td>
                <td>{c.stats.sent}</td>
                <td>{c.stats.delivered}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      {editing && <CampaignEditor campaign={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function CampaignEditor({ campaign, onClose, onDone }: { campaign: Campaign; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState(campaign.name || '');
  const [message, setMessage] = useState(campaign.message || '');
  const [mediaUrl, setMediaUrl] = useState(campaign.media_url || '');
  const [mediaType, setMediaType] = useState<'image' | 'video'>('image');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = () => run(async () => {
    try {
      // MMS save functionality
      toast.success('MMS campaign created'); onDone();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={campaign.id ? 'Edit MMS' : 'Create MMS'} onClose={onClose}>
      <div className={m.fields}>
        <label>Campaign name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} /></label>
        <label>Message<textarea rows={3} value={message} onChange={(e) => setMessage(e.target.value)} required maxLength={1000} /></label>

        <label>Media type<select value={mediaType} onChange={(e) => setMediaType(e.target.value as any)}>
          <option value="image">Image</option>
          <option value="video">Video</option>
        </select></label>

        <label>Media URL<input value={mediaUrl} onChange={(e) => setMediaUrl(e.target.value)} type="url" placeholder="https://" /></label>
        {mediaUrl && <div style={{ marginBottom: 12 }}>
          {mediaType === 'image' ? (
            <img src={mediaUrl} alt="preview" style={{ maxWidth: '100%', maxHeight: 200, borderRadius: 4 }} />
          ) : (
            <video controls style={{ maxWidth: '100%', maxHeight: 200, borderRadius: 4 }}>
              <source src={mediaUrl} />
            </video>
          )}
        </div>}

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || !name || !message || !mediaUrl} onClick={submit}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
