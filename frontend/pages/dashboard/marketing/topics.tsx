// Marketing > Email topics: the preference centre. People pick which kinds of email they want on the
// page linked from every marketing email (/lp/preferences). A campaign with a topic skips anyone who
// turned that topic off. Tables and RPCs: marketing.email_topics, marketing.topic_optouts,
// marketing.topics_get / topic_save / topic_delete / campaign_set_topic (migration 911).
import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import MarketingNav from '@/components/MarketingNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function EmailTopics() {
  return <AppShell><TopicsApp /></AppShell>;
}

type Topic = { id: string; name: string; description: string | null; active: boolean; sort: number; opted_out: number; campaigns: number; created_at: string };
type Campaign = { id: string; name: string; status: string; topic_id: string | null; updated_at: string };
type Data = { can_manage: boolean; topics: Topic[]; campaigns: Campaign[] };

const EMPTY = { id: '', name: '', description: '', active: true };
const CAMPAIGN_STATUS: Record<string, string> = { draft: 'Draft', scheduled: 'Scheduled', sending: 'Sending', sent: 'Sent', paused: 'Paused', cancelled: 'Cancelled' };

function TopicsApp() {
  const account = useAccount();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState(EMPTY);
  const [formError, setFormError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('marketing', 'topics_get')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account) load(); }, [account?.tenantId, load]);

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setData(await rpc<Data>('marketing', 'topic_save', { p_data: { ...form, id: form.id || null } }));
        toast.success(form.id ? 'Topic saved' : 'Topic added');
        setForm(EMPTY);
        setFormError('');
      } catch (err: any) { setFormError(err.message); }
    });
  };

  const toggle = (t: Topic) => run(async () => {
    try {
      setData(await rpc<Data>('marketing', 'topic_save', { p_data: { id: t.id, name: t.name, description: t.description, active: !t.active } }));
      toast.success(t.active ? 'Hidden from the preference page' : 'Shown on the preference page');
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  });

  const remove = (t: Topic) => run(async () => {
    const extra = t.campaigns > 0 ? ` ${t.campaigns} campaign${t.campaigns === 1 ? '' : 's'} will have no topic.` : '';
    if (!(await confirmDialog(`Delete “${t.name}”? The ${t.opted_out} opt-out${t.opted_out === 1 ? '' : 's'} for it go too.${extra}`))) return;
    try {
      setData(await rpc<Data>('marketing', 'topic_delete', { p_id: t.id }));
      if (form.id === t.id) setForm(EMPTY);
      toast.success('Topic deleted');
    } catch (err: any) { toast.error('That didn’t delete', { detail: err.message }); }
  });

  const setTopic = (c: Campaign, topic: string) => run(async () => {
    try {
      setData(await rpc<Data>('marketing', 'campaign_set_topic', { p_campaign: c.id, p_topic: topic || null }));
      toast.success(topic ? 'Topic set' : 'Topic removed');
    } catch (err: any) { toast.error('That didn’t save', { detail: err.message }); }
  });

  const head = (
    <PageHead title="Email topics" line="Let people choose which emails they get instead of unsubscribing from everything.">
      <Link href="/dashboard/setup/email-sending" className="button ghost">Sending domain</Link>
    </PageHead>
  );
  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Topics didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack" aria-busy="true"><MarketingNav />{head}<SkeletonTable rows={4} columns={3} /></div>;
  const manage = data.can_manage;
  const topicName = (id: string | null) => data.topics.find((t) => t.id === id)?.name;

  return (
    <div className="stack">
      <MarketingNav />
      {head}

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Topics</h3>
        <p className="muted small" style={{ margin: 0 }}>
          Every marketing email has an unsubscribe link. From there people can open your preference page and keep only the topics they want.
          Order and invoice emails are never affected.
        </p>
        {data.topics.length === 0 ? (
          <div className="empty-state is-compact">
            <h3>No topics yet</h3>
            <p>Add a few, like “Product news”, “Offers” or “Events”. Without topics, the only choice people have is to unsubscribe from everything.</p>
          </div>
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Topic</th><th scope="col">Opted out</th><th scope="col">Campaigns</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {data.topics.map((t) => (
                  <tr key={t.id}>
                    <td>
                      <strong>{t.name}</strong> {!t.active && <span className="badge inactive">Hidden</span>}
                      {t.description && <div className="muted small">{t.description}</div>}
                    </td>
                    <td>{t.opted_out}</td>
                    <td>{t.campaigns}</td>
                    <td>
                      {manage && (
                        <span style={{ display: 'flex', gap: 6, flexWrap: 'wrap', justifyContent: 'flex-end' }}>
                          <button type="button" className="ghost small" disabled={busy}
                            onClick={() => setForm({ id: t.id, name: t.name, description: t.description || '', active: t.active })}>Edit</button>
                          <button type="button" className="ghost small" disabled={busy} onClick={() => toggle(t)}>{t.active ? 'Hide' : 'Show'}</button>
                          <button type="button" className="ghost small" disabled={busy} onClick={() => remove(t)}>Delete</button>
                        </span>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {manage && (
        <section className="card stack">
          <h3 style={{ margin: 0 }}>{form.id ? 'Edit topic' : 'Add a topic'}</h3>
          <form onSubmit={save} className="stack" noValidate>
            <div style={{ display: 'flex', gap: 12, flexWrap: 'wrap' }}>
              <label style={{ flex: '1 1 200px' }}>
                Name
                <input value={form.name} maxLength={80} disabled={busy} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Product news" />
              </label>
              <label style={{ flex: '2 1 280px' }}>
                What people get (optional)
                <input value={form.description} maxLength={300} disabled={busy} onChange={(e) => setForm({ ...form, description: e.target.value })} placeholder="New features, about once a month" />
              </label>
            </div>
            {formError && <p className="error" role="alert" style={{ margin: 0 }}>{formError}</p>}
            <div className="form-actions">
              <button type="submit" className="primary" disabled={busy || !form.name.trim()}>{busy ? 'Saving…' : form.id ? 'Save topic' : 'Add topic'}</button>
              {form.id && <button type="button" disabled={busy} onClick={() => { setForm(EMPTY); setFormError(''); }}>Cancel</button>}
            </div>
          </form>
        </section>
      )}

      <section className="card stack">
        <h3 style={{ margin: 0 }}>Campaign topics</h3>
        <p className="muted small" style={{ margin: 0 }}>Give each email campaign a topic. When it sends, anyone who turned that topic off is skipped.</p>
        {data.campaigns.length === 0 ? <p className="muted" style={{ margin: 0 }}>No email campaigns yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th scope="col">Campaign</th><th scope="col">Status</th><th scope="col">Topic</th></tr></thead>
              <tbody>
                {data.campaigns.map((c) => (
                  <tr key={c.id}>
                    <td><Link href={`/dashboard/marketing/campaign/${c.id}`}>{c.name}</Link></td>
                    <td>{CAMPAIGN_STATUS[c.status] || c.status}</td>
                    <td>
                      {manage && c.status !== 'sent' && data.topics.length > 0 ? (
                        <select value={c.topic_id || ''} disabled={busy} aria-label={`Topic for ${c.name}`} onChange={(e) => setTopic(c, e.target.value)} style={{ minWidth: 160 }}>
                          <option value="">No topic</option>
                          {data.topics.map((t) => <option key={t.id} value={t.id}>{t.name}{t.active ? '' : ' (hidden)'}</option>)}
                        </select>
                      ) : (topicName(c.topic_id) || <span className="muted">No topic</span>)}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </div>
  );
}
