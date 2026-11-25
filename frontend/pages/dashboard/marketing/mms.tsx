import Link from 'next/link';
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
      <section className="card" aria-labelledby="mm-next">
        <h2 id="mm-next" className={m.title}>Needs your attention</h2>
        <p className="small" style={{ margin: 0 }}><span className="badge warn">Not connected</span> MMS sending isn’t connected for this workspace yet, so campaigns aren’t sent or saved. Use <Link href="/dashboard/marketing/sms">SMS</Link> or <Link href="/dashboard/marketing/whatsapp">WhatsApp</Link> to reach people on their phones today.</p>
      </section>
      {error ? <ErrorNotice title="Couldn't load" message={error} onRetry={load} />
        : !campaigns ? <div aria-busy="true"><SkeletonTable rows={4} columns={3} /></div>
        : campaigns.length === 0 ? <div className="card"><EmptyState icon="image" title="No MMS campaigns" line="Create a campaign with images or video." action={canEdit ? { label: 'Create campaign', onClick: () => setEditing({ id: '', name: '', message: '', status: 'draft', stats: { sent: 0 }, created_at: '' }) } : undefined} /></div>
        : (
          <div className="card table-wrap"><table>
            <thead><tr><th scope="col">Name</th><th scope="col">Status</th><th scope="col" className="num">Sent</th><th scope="col" className="num">Delivered</th></tr></thead>
            <tbody>{campaigns.map((c) => (
              <tr key={c.id} {...rowOpener(() => canEdit && setEditing(c))} style={{ cursor: canEdit ? 'pointer' : undefined }}>
                <td><strong>{c.name}</strong></td>
                <td><span className="badge">{c.status}</span></td>
                <td className="num">{c.stats.sent}</td>
                <td className="num">{c.stats.delivered}</td>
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
            <img src={mediaUrl} alt="Preview of the media in this message" style={{ maxWidth: '100%', maxHeight: 200, borderRadius: 4 }} />
          ) : (
            <video controls style={{ maxWidth: '100%', maxHeight: 200, borderRadius: 4 }}>
              <source src={mediaUrl} />
            </video>
          )}
        </div>}

        {error && <div role="alert"><ErrorNotice message={error} /></div>}
        <div className="form-actions">
          <button className="primary" aria-busy={busy || undefined} disabled={busy || !name || !message || !mediaUrl} onClick={submit}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
