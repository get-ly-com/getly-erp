import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import shopCss from '@/styles/shop.module.css';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import ShopNav, { Attention } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function ShopReviews() {
  return <AppShell><ReviewsApp /></AppShell>;
}

type Review = {
  id: string; item_id: string; product: string; rating: number; title: string | null; body: string | null; author_name: string; email: string | null;
  verified: boolean; source: 'buyer' | 'staff'; status: 'pending' | 'published' | 'hidden'; reply: string | null; order_number: number | null; created_at: string;
};
type Data = {
  settings: { reviews_on: boolean; review_days: number; review_auto_publish: boolean };
  counts: { pending: number; published: number; hidden: number; average: number | null };
  requests: { waiting: number; sent: number; answered: number };
  reviews: Review[];
  products: { item_id: string; name: string }[];
};

const STATUS: Record<Review['status'], [string, string]> = { pending: ['pending', 'Waiting for approval'], published: ['paid', 'On the shop'], hidden: ['void', 'Hidden'] };
const Stars = ({ value }: { value: number }) => (
  <span aria-label={`${value} out of 5 stars`} style={{ color: 'var(--warn)', letterSpacing: 1 }}>{'★★★★★'.slice(0, Math.round(value))}<span style={{ color: 'var(--border-strong)' }}>{'★★★★★'.slice(Math.round(value))}</span></span>
);

function ReviewsApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const [data, setData] = useState<Data | null>(null);
  const [filter, setFilter] = useState('pending');
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [replying, setReplying] = useState<Review | null>(null);
  const [askNumber, setAskNumber] = useState('');
  const [settings, setSettings] = useState({ reviews_on: true, review_days: '7', review_auto_publish: false });
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const d = await rpc<Data>('commerce', 'list_reviews', { p_status: filter || null });
      setData(d);
      setSettings({ reviews_on: d.settings.reviews_on, review_days: String(d.settings.review_days), review_auto_publish: d.settings.review_auto_publish });
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [filter]);
  useEffect(() => { load(); }, [load]);

  const moderate = (r: Review, status: Review['status'], reply?: string) => run(async () => {
    try {
      await rpc('commerce', 'moderate_review', { p_id: r.id, p_status: status, p_reply: reply ?? null });
      toast.success(status === 'published' ? 'Published' : status === 'hidden' ? 'Hidden' : 'Saved');
      setReplying(null); load();
    } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });

  const ask = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await rpc<{ email: string }>('commerce', 'request_review_now', { p_order_number: Number(askNumber) });
        toast.success('Review request on its way', { detail: `Sent to ${r.email}` });
        setAskNumber(''); load();
      } catch (err: any) { toast.error('Not sent', { detail: err.message }); }
    });
  };

  const saveSettings = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'save_growth_settings', { p_data: { ...settings, review_days: Number(settings.review_days) } });
        toast.success('Saved'); load();
      } catch (err: any) { toast.error('Not saved', { detail: err.message }); }
    });
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Reviews</h1>
        <p className="muted">Buyers rate what they bought from a link we email after the order. You choose what shows on the shop.</p>
      </div>
      {canEdit && data && <button className="primary" onClick={() => setAdding(true)}>Add a review</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Reviews didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={5} /></div>;

  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="No review is waiting for you." items={[
        data.counts.pending > 0 && { label: `${data.counts.pending} ${data.counts.pending === 1 ? 'review waits' : 'reviews wait'} for approval`, onClick: () => setFilter('pending'), cta: 'Review', tone: 'warn' }
      ]} />
      <div className="stats">
        <div className="card"><span className="muted small">Average rating</span><strong>{data.counts.average ?? '-'}</strong>{data.counts.average != null && <Stars value={data.counts.average} />}</div>
        <Stat label="Waiting for approval" value={data.counts.pending} tone={data.counts.pending > 0 ? 'warn' : 'good'} note={data.counts.pending > 0 ? 'Approve or hide them below' : 'Nothing to approve'} />
        <Stat label="On the shop" value={data.counts.published} />
        <div className="card"><span className="muted small">Requests sent</span><strong>{data.requests.sent}</strong><span className="muted small">{data.requests.answered} answered, {data.requests.waiting} waiting</span></div>
      </div>

      <section className="card">
        <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center', gap: 12, flexWrap: 'wrap' }}>
          <h2 style={{ margin: 0, fontSize: 18 }}>Reviews</h2>
          <Segmented label="Show" value={filter} onChange={setFilter}
            options={[{ value: 'pending', label: `Waiting (${data.counts.pending})` }, { value: 'published', label: `On the shop (${data.counts.published})` }, { value: 'hidden', label: 'Hidden' }, { value: '', label: 'All' }]} />
        </div>
        {data.reviews.length === 0 ? (
          <EmptyState icon="inbox" compact title={filter === 'pending' ? 'Nothing waiting for approval' : 'No reviews here'}
            line="Review requests go out automatically after online orders. You can also ask a buyer now, or type in a review you got another way." />
        ) : (
          <div className={`table-wrap ${shopCss.hide3}`}>
            <table>
              <thead><tr><th>Product</th><th>Review</th><th>From</th><th>Status</th>{canEdit && <th />}</tr></thead>
              <tbody>
                {data.reviews.map((r) => {
                  const [tone, label] = STATUS[r.status];
                  return (
                    <tr key={r.id}>
                      <td className="wrap"><strong>{r.product}</strong></td>
                      <td className="wrap">
                        <Stars value={r.rating} />{r.title && <strong> {r.title}</strong>}
                        {r.body && <div className="small" style={{ whiteSpace: 'pre-line' }}>{r.body}</div>}
                        {r.reply && <div className="small muted">Your reply: {r.reply}</div>}
                      </td>
                      <td className="small">
                        {r.author_name}{r.verified && <span className="badge paid" style={{ marginLeft: 6 }}>Verified buyer</span>}
                        <div className="muted">{r.source === 'staff' ? 'Added by your team' : r.email}{r.order_number ? ` · order #${r.order_number}` : ''}</div>
                        <div className="muted">{new Date(r.created_at).toLocaleDateString()}</div>
                      </td>
                      <td><span className={`badge ${tone}`}>{label}</span></td>
                      {canEdit && (
                        <td className="row-actions">
                          {r.status !== 'published' && <button className="small primary" disabled={busy} onClick={() => moderate(r, 'published')}>Publish</button>}{' '}
                          {r.status !== 'hidden' && <button className="small" disabled={busy} onClick={() => moderate(r, 'hidden')}>Hide</button>}{' '}
                          <button className="small ghost" onClick={() => setReplying(r)}>Reply</button>
                        </td>
                      )}
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
      </section>

      <div className="stats" style={{ gridTemplateColumns: 'repeat(auto-fit, minmax(280px, 1fr))' }}>
        <section className="card">
          <h2 style={{ marginTop: 0, fontSize: 18 }}>Asking for reviews</h2>
          <form onSubmit={saveSettings}>
            <fieldset disabled={!canEdit || busy} style={{ border: 0, padding: 0, margin: 0 }} className="stack">
              <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={settings.reviews_on} onChange={(e) => setSettings({ ...settings, reviews_on: e.target.checked })} /> Email buyers a review link after online orders</label>
              <label>Days after the order<input type="number" min={0} max={60} value={settings.review_days} onChange={(e) => setSettings({ ...settings, review_days: e.target.value })} /></label>
              <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}><input type="checkbox" checked={settings.review_auto_publish} onChange={(e) => setSettings({ ...settings, review_auto_publish: e.target.checked })} /> Publish buyer reviews straight away, without approval</label>
            </fieldset>
            {canEdit && <div className="form-actions"><button className="primary" disabled={busy}>Save</button></div>}
          </form>
        </section>
        {canEdit && (
          <section className="card">
            <h2 style={{ marginTop: 0, fontSize: 18 }}>Ask a buyer now</h2>
            <form onSubmit={ask} className="stack">
              <label>Order number<input required inputMode="numeric" pattern="[0-9]+" value={askNumber} onChange={(e) => setAskNumber(e.target.value)} placeholder="1024" /></label>
              <div className="form-actions"><button className="primary" disabled={busy || !askNumber}>Send review request</button></div>
            </form>
            <p className="muted small">Works for any order with an email address, in store or online. One request per order.</p>
          </section>
        )}
      </div>

      {adding && <AddReview products={data.products} onClose={() => setAdding(false)} onSaved={load} />}
      {replying && <ReplyForm review={replying} busy={busy} onClose={() => setReplying(null)} onSave={(reply) => moderate(replying, replying.status, reply)} />}
    </div>
  );
}

function ReplyForm({ review, busy, onClose, onSave }: { review: Review; busy: boolean; onClose: () => void; onSave: (reply: string) => void }) {
  const [reply, setReply] = useState(review.reply || '');
  return (
    <Modal title={`Reply to ${review.author_name}`} onClose={onClose}>
      <form onSubmit={(e) => { e.preventDefault(); onSave(reply); }} className="stack">
        <label>Your reply<textarea rows={4} maxLength={1500} value={reply} onChange={(e) => setReply(e.target.value)} placeholder="Shown under the review on your shop" /></label>
        <div className="form-actions"><button className="primary" disabled={busy}>Save reply</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function AddReview({ products, onClose, onSaved }: { products: Data['products']; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ item_id: products[0]?.item_id || '', rating: '5', author_name: '', title: '', body: '', order_number: '' });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm({ ...form, [k]: e.target.value });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('commerce', 'add_review', { p_data: form });
        toast.success('Review added', { detail: 'It shows on your shop now.' });
        onSaved(); onClose();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Add a review" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Product
            <select required value={form.item_id} onChange={set('item_id')}>
              {products.map((p) => <option key={p.item_id} value={p.item_id}>{p.name}</option>)}
            </select>
          </label>
          <label>Stars
            <select value={form.rating} onChange={set('rating')}>{[5, 4, 3, 2, 1].map((n) => <option key={n} value={n}>{n} {n === 1 ? 'star' : 'stars'}</option>)}</select>
          </label>
          <label>Who wrote it<input required maxLength={80} value={form.author_name} onChange={set('author_name')} placeholder="Sam Smith" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Title<input maxLength={120} value={form.title} onChange={set('title')} placeholder="Optional" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Review<textarea rows={4} maxLength={3000} value={form.body} onChange={set('body')} /></label>
          <label>Order number<input inputMode="numeric" value={form.order_number} onChange={set('order_number')} placeholder="Optional" />
            <span className="muted small">Marks it as a verified buyer if that order has the product</span>
          </label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy}>Add review</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
