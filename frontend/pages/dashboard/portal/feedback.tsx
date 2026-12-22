import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PortalNav from '@/components/PortalNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Customer feedback (migration 8280): star ratings and comments from the portal, grouped by area so the weakest
// part of the service is plain to see. Each item can be marked seen or acted on, with a reply.

type Item = { id: string; customer_name: string | null; rating: number; comment: string | null; area: string;
  status: 'new' | 'seen' | 'acted'; reply: string | null; created_at: string };
type Data = { items: Item[]; by_area: { area: string; count: number; avg: number }[] };

const STATUS_LABEL = { new: 'New', seen: 'Seen', acted: 'Acted on' };

export default function PortalFeedback() {
  return <AppShell><Feedback /></AppShell>;
}

function Feedback() {
  const [d, setD] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState({ customer: '', rating: 5, comment: '', area: 'General' });
  const [replies, setReplies] = useState<Record<string, string>>({});
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setD(await rpc<Data>('crm', 'cp_feedback_list')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const add = () => run(async () => {
    try {
      await rpc('crm', 'cp_feedback_add', { p_customer: form.customer, p_rating: form.rating, p_comment: form.comment, p_area: form.area });
      toast.success('Feedback added'); setForm({ customer: '', rating: 5, comment: '', area: form.area }); load();
    } catch (err: any) { toast.error('Couldn’t add the feedback', { detail: err.message }); }
  });

  const mark = (it: Item, status: Item['status']) => run(async () => {
    try {
      await rpc('crm', 'cp_feedback_update', { p_id: it.id, p_status: status, p_reply: replies[it.id] || null });
      toast.success(`Marked ${STATUS_LABEL[status].toLowerCase()}`); setReplies((r) => ({ ...r, [it.id]: '' })); load();
    } catch (err: any) { toast.error('Couldn’t update the feedback', { detail: err.message }); }
  });

  const head = (
    <div className="page-head"><div>
      <h1>Customer feedback</h1>
      <p className="muted">Ratings and comments customers leave in the portal. The lowest rated areas come first. A reply shows in the customer’s portal and they get an email about it.</p>
    </div></div>
  );
  if (error) return <div className="stack"><PortalNav />{head}<ErrorNotice title="Feedback didn’t load" message={error} onRetry={load} /></div>;
  if (!d) return <div className="stack"><PortalNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  return (
    <div className="stack">
      <PortalNav />
      {head}
      {d.by_area.length > 0 && (
        <section className="stats">
          {d.by_area.map((a) => (
            <div key={a.area} className="card"><div className="muted small">{a.area}, last 90 days</div>
              <strong className={a.avg < 3 ? 'text-danger' : ''}>{a.avg} / 5</strong>
              <div className="muted small">{a.count} rating{a.count === 1 ? '' : 's'}</div></div>
          ))}
        </section>
      )}

      <section className="card stack">
        <h2>Add feedback you received</h2>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <input placeholder="Customer (optional)" maxLength={120} value={form.customer} onChange={(e) => setForm({ ...form, customer: e.target.value })} />
          <label>Stars{' '}
            <select value={form.rating} onChange={(e) => setForm({ ...form, rating: Number(e.target.value) })}>
              {[5, 4, 3, 2, 1].map((n) => <option key={n} value={n}>{n}</option>)}
            </select>
          </label>
          <input placeholder="Area, e.g. Delivery" maxLength={60} value={form.area} onChange={(e) => setForm({ ...form, area: e.target.value })} />
          <input style={{ flex: 1, minWidth: 220 }} placeholder="Comment" maxLength={2000} value={form.comment} onChange={(e) => setForm({ ...form, comment: e.target.value })} />
          <button className="btn" disabled={busy} onClick={add}>Add</button>
        </div>
      </section>

      {d.items.length === 0 ? <EmptyState icon="reviews" title="No feedback yet" line="Ratings from the portal will show here." />
        : (
          <table className="table">
            <thead><tr><th>When</th><th>Customer</th><th>Stars</th><th>Area</th><th>Comment</th><th>Status</th><th>Reply</th></tr></thead>
            <tbody>
              {d.items.map((it) => (
                <tr key={it.id}>
                  <td>{formatDate(it.created_at)}</td>
                  <td>{it.customer_name || '—'}</td>
                  <td className={it.rating <= 2 ? 'text-danger' : ''}>{it.rating}</td>
                  <td>{it.area}</td>
                  <td>{it.comment || '—'}</td>
                  <td>{STATUS_LABEL[it.status]}</td>
                  <td className="stack" style={{ gap: 4 }}>
                    {it.reply && <div className="small">{it.reply}</div>}
                    <input placeholder="Reply (optional)" maxLength={2000} value={replies[it.id] || ''}
                      onChange={(e) => { const v = e.target.value; setReplies((r) => ({ ...r, [it.id]: v })); }} />
                    <div className="row" style={{ gap: 6 }}>
                      <button className="btn small" disabled={busy} onClick={() => mark(it, 'seen')}>Seen</button>
                      <button className="btn small" disabled={busy} onClick={() => mark(it, 'acted')}>Acted on</button>
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
    </div>
  );
}
