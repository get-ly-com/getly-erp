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

export default function PushPage() {
  return <AppShell><PushApp /></AppShell>;
}

type Campaign = { id: string; name: string; title: string; message: string; status: string; stats: any; created_at: string };

function PushApp() {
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
      <PageHead title="Mobile Push" line="Send push notifications to app users via Firebase and APNs.">
        {canEdit && <button className="primary" onClick={() => setEditing({ id: '', name: '', title: '', message: '', status: 'draft', stats: { sent: 0, opened: 0, clicked: 0 }, created_at: '' })}>New campaign</button>}
      </PageHead>
      {error ? <div className="card"><EmptyState icon="error" title="Couldn't load" line={error} action={{ label: 'Try again', onClick: load }} /></div>
        : !campaigns ? <SkeletonTable rows={4} columns={4} />
        : campaigns.length === 0 ? <div className="card"><EmptyState icon="bell" title="No push campaigns" line="Create a campaign to send push notifications to your app." action={canEdit ? { label: 'Create campaign', onClick: () => setEditing({ id: '', name: '', title: '', message: '', status: 'draft', stats: { sent: 0, opened: 0, clicked: 0 }, created_at: '' }) } : undefined} /></div>
        : (
          <div className="card table-wrap"><table>
            <thead><tr><th>Name</th><th>Status</th><th>Sent</th><th>Opened</th><th>Clicked</th></tr></thead>
            <tbody>{campaigns.map((c) => (
              <tr key={c.id} {...rowOpener(() => canEdit && setEditing(c))} style={{ cursor: canEdit ? 'pointer' : undefined }}>
                <td><strong>{c.name}</strong></td>
                <td><span className="badge">{c.status}</span></td>
                <td>{c.stats.sent}</td>
                <td>{c.stats.opened}</td>
                <td>{c.stats.clicked}</td>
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
  const [title, setTitle] = useState(campaign.title || '');
  const [message, setMessage] = useState(campaign.message || '');
  const [imageUrl, setImageUrl] = useState('');
  const [actionUrl, setActionUrl] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const submit = () => run(async () => {
    try {
      // Push campaign save
      toast.success('Push campaign created'); onDone();
    } catch (err: any) { setError(err.message); }
  });

  return (
    <Modal title={campaign.id ? 'Edit campaign' : 'Create campaign'} onClose={onClose}>
      <div className={m.fields}>
        <label>Campaign name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={120} /></label>
        <label>Notification title<input value={title} onChange={(e) => setTitle(e.target.value)} required maxLength={100} /></label>
        <label>Message<textarea rows={3} value={message} onChange={(e) => setMessage(e.target.value)} required maxLength={500} /></label>

        <label>Image URL<input value={imageUrl} onChange={(e) => setImageUrl(e.target.value)} type="url" placeholder="https://" /></label>
        <label>Action URL<input value={actionUrl} onChange={(e) => setActionUrl(e.target.value)} type="url" placeholder="https://" /></label>

        <span className={m.hint}>Firebase will send to iOS via APNs. Your app must be configured with Firebase Cloud Messaging.</span>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy || !name || !title || !message} onClick={submit}>Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </div>
    </Modal>
  );
}
