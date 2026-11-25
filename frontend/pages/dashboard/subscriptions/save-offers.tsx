import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Save offers: when a customer cancels on their billing page, they first see an offer picked by their reason.
// A discount for some months, a pause, or a cheaper plan. Every yes and no is counted here.
export default function SaveOffers() {
  return <AppShell><SaveOffersApp /></AppShell>;
}

const TYPE: Record<string, string> = { discount: 'Discount', pause: 'Pause', downgrade: 'Cheaper plan' };
const describe = (o: any) =>
  o.offer_type === 'discount' ? `${Number(o.percent_off)}% off for ${o.discount_months} month${o.discount_months === 1 ? '' : 's'}`
    : o.offer_type === 'pause' ? `Pause for ${o.pause_months} month${o.pause_months === 1 ? '' : 's'}`
      : `Move to ${o.downgrade_plan_name || 'a plan that was removed'}`;
const rate = (a: number, d: number) => (a + d > 0 ? `${Math.round((a / (a + d)) * 100)}%` : 'n/a');

const BLANK = { id: '', name: '', offer_type: 'discount', percent_off: '25', discount_months: '3', pause_months: '1', downgrade_plan_id: '', reasons: [] as string[], headline: '', message: '', position: '0' };

function SaveOffersApp() {
  const canEditAccount = !!useAccount()?.canEdit;
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('billing', 'save_offers_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const canEdit = canEditAccount && !!data?.can_edit;
  const head = (
    <div className="page-head">
      <div>
        <h1>Save offers</h1>
        <p className="muted">When a customer cancels on their billing page, they see one offer first, chosen by why they are leaving. If they say no, the subscription ends as before.</p>
      </div>
      {canEdit && <button type="button" className="primary" onClick={() => setForm({ ...BLANK, downgrade_plan_id: data.plans[0]?.id || '' })}>Add offer</button>}
    </div>
  );
  if (error) return <div className="stack"><SubscriptionsNav />{head}<ErrorNotice title="Save offers didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><SubscriptionsNav />{head}<SkeletonStats count={4} /><SkeletonTable rows={4} columns={5} /></div>;

  const st = data.stats;
  const reasonLabel = (r: string) => data.reasons.find((x: any) => x.value === r)?.label || r;

  const toggle = (o: any) => run(async () => {
    try {
      await rpc('billing', 'set_save_offer_active', { p_id: o.id, p_active: !o.is_active });
      toast.success(o.is_active ? 'Offer switched off' : 'Offer switched on');
      await load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remove = (o: any) => run(async () => {
    if (!(await confirmDialog(`Delete "${o.name}"? Its answers stay in the numbers.`))) return;
    try {
      await rpc('billing', 'delete_save_offer', { p_id: o.id });
      toast.success('Offer deleted');
      await load();
    } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <SubscriptionsNav />
      {head}

      <div className="stats">
        <div className="card"><div className="stat-label">Customers kept</div><div className="stat-value">{st.accepted}</div><span className="muted">{st.still_active} still subscribed</span></div>
        <div className="card"><div className="stat-label">Said no</div><div className="stat-value">{st.declined}</div><span className="muted">Then cancelled</span></div>
        <div className="card"><div className="stat-label">Save rate, 90 days</div><div className="stat-value">{rate(Number(st.accepted_90), Number(st.declined_90))}</div><span className="muted">{st.accepted_90} of {Number(st.accepted_90) + Number(st.declined_90)} offers taken</span></div>
        <div className="card"><div className="stat-label">Monthly revenue kept</div><div className="stat-value">{money(st.mrr_saved)}</div><span className="muted">Before any discount</span></div>
      </div>
      {Number(data.cancels_without_offer_90) > 0 && (
        <p className="muted small">{data.cancels_without_offer_90} customer {Number(data.cancels_without_offer_90) === 1 ? 'cancel' : 'cancels'} in the last 90 days had no offer to show. Add an offer for their reason to try to keep them.</p>
      )}

      <section className="card">
        <h2>Offers</h2>
        {data.offers.length === 0 ? (
          <EmptyState compact title="No save offers yet" line="Add one, for example 25% off for 3 months when the price is the reason."
            action={canEdit ? { label: 'Add offer', onClick: () => setForm({ ...BLANK, downgrade_plan_id: data.plans[0]?.id || '' }) } : undefined} />
        ) : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>Offer</th><th>Shown when</th><th className="num">Kept</th><th className="num">Said no</th><th className="num">Rate</th><th /></tr></thead>
              <tbody>
                {data.offers.map((o: any) => (
                  <tr key={o.id} className={o.is_active ? '' : 'muted'}>
                    <td className="wrap"><strong>{o.name}</strong> <span className="badge">{TYPE[o.offer_type]}</span>{!o.is_active && <> <span className="badge inactive">Off</span></>}<div className="muted small">{describe(o)}</div></td>
                    <td className="wrap">{o.reasons.length === 0 ? 'Any reason' : o.reasons.map(reasonLabel).join(', ')}</td>
                    <td className="num">{o.accepted}</td>
                    <td className="num">{o.declined}</td>
                    <td className="num">{rate(Number(o.accepted), Number(o.declined))}</td>
                    <td className="num">
                      {canEdit && <>
                        <button type="button" className="ghost small" onClick={() => setForm({ id: o.id, name: o.name, offer_type: o.offer_type, percent_off: String(o.percent_off ?? '25'),
                          discount_months: String(o.discount_months ?? '3'), pause_months: String(o.pause_months ?? '1'), downgrade_plan_id: o.downgrade_plan_id || data.plans[0]?.id || '',
                          reasons: o.reasons, headline: o.headline || '', message: o.message || '', position: String(o.position) })}>Edit</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => toggle(o)}>{o.is_active ? 'Switch off' : 'Switch on'}</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => remove(o)}>Delete</button>
                      </>}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
        <p className="muted small">An offer for a specific reason is shown before one for any reason. A customer gets one accepted offer a year, and a discount is only offered when no coupon is running.</p>
      </section>

      {data.by_reason.length > 0 && (
        <section className="card">
          <h2>By reason</h2>
          <div className="table-wrap">
            <table>
              <thead><tr><th>Why they wanted to leave</th><th className="num">Kept</th><th className="num">Said no</th><th className="num">Rate</th></tr></thead>
              <tbody>{data.by_reason.map((r: any) => <tr key={r.reason}><td>{r.label}</td><td className="num">{r.accepted}</td><td className="num">{r.declined}</td><td className="num">{rate(r.accepted, r.declined)}</td></tr>)}</tbody>
            </table>
          </div>
        </section>
      )}

      <section className="card">
        <h2>Latest answers</h2>
        {data.recent.length === 0 ? <p className="muted">No customer has seen an offer yet.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>When</th><th>Customer</th><th>Reason</th><th>Offer</th><th>Answer</th></tr></thead>
              <tbody>
                {data.recent.map((r: any) => (
                  <tr key={r.id}>
                    <td>{formatDate(r.created_at)}</td>
                    <td className="wrap"><a href={`/dashboard/subscriptions/${r.subscription_id}`}>{r.customer_name || r.subscription}</a><div className="muted small">{r.subscription}</div></td>
                    <td className="wrap">{r.reason_label}{r.note && <div className="muted small">{r.note}</div>}</td>
                    <td className="wrap">{r.offer_name}<div className="muted small">{TYPE[r.offer_type]}{r.resume_on ? `, back on ${formatDate(r.resume_on)}` : ''}</div></td>
                    <td><span className={`badge ${r.outcome === 'accepted' ? 'paid' : 'overdue'}`}>{r.outcome === 'accepted' ? 'Stayed' : 'Cancelled'}</span></td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>

      {form && <OfferForm initial={form} plans={data.plans} reasons={data.reasons} onClose={() => setForm(null)} onSaved={() => { setForm(null); load(); }} />}
    </div>
  );
}

function OfferForm({ initial, plans, reasons, onClose, onSaved }: { initial: typeof BLANK; plans: any[]; reasons: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState(initial);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof BLANK, value: any) => setForm((f) => ({ ...f, [key]: value }));
  const flip = (r: string) => set('reasons', form.reasons.includes(r) ? form.reasons.filter((x) => x !== r) : [...form.reasons, r]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('billing', 'save_save_offer', {
          p_id: form.id || null,
          p_data: {
            name: form.name, offer_type: form.offer_type, reasons: form.reasons, headline: form.headline, message: form.message, position: Number(form.position) || 0,
            percent_off: form.offer_type === 'discount' ? Number(form.percent_off) : null,
            discount_months: form.offer_type === 'discount' ? Number(form.discount_months) : null,
            pause_months: form.offer_type === 'pause' ? Number(form.pause_months) : null,
            downgrade_plan_id: form.offer_type === 'downgrade' ? form.downgrade_plan_id : null
          }
        });
        toast.success(form.id ? 'Offer saved' : 'Offer added');
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <Modal title={form.id ? 'Edit save offer' : 'Add a save offer'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="e.g. Quarter off for 3 months" autoFocus /></label>
          <label>Offer
            <select value={form.offer_type} onChange={(e) => set('offer_type', e.target.value)}>
              <option value="discount">A discount for some months</option>
              <option value="pause">A pause</option>
              <option value="downgrade">A cheaper plan</option>
            </select>
          </label>
          {form.offer_type === 'discount' && <>
            <label>Percent off<input type="number" min="1" max="100" step="0.01" required value={form.percent_off} onChange={(e) => set('percent_off', e.target.value)} /></label>
            <label>For how many months<input type="number" min="1" max="24" step="1" required value={form.discount_months} onChange={(e) => set('discount_months', e.target.value)} /></label>
          </>}
          {form.offer_type === 'pause' && (
            <label>Pause for (months)<input type="number" min="1" max="6" step="1" required value={form.pause_months} onChange={(e) => set('pause_months', e.target.value)} /></label>
          )}
          {form.offer_type === 'downgrade' && (
            <label>Plan to offer
              <select required value={form.downgrade_plan_id} onChange={(e) => set('downgrade_plan_id', e.target.value)}>
                {plans.length === 0 && <option value="">Add a plan first</option>}
                {plans.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <label>Order<input type="number" min="0" step="1" value={form.position} onChange={(e) => set('position', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Headline<input maxLength={160} value={form.headline} onChange={(e) => set('headline', e.target.value)} placeholder="Optional, a default is used" /></label>
          <label style={{ gridColumn: '1 / -1' }}>Message<textarea rows={2} maxLength={600} value={form.message} onChange={(e) => set('message', e.target.value)} placeholder="Optional, a line or two in your own words" /></label>
        </div>
        <fieldset style={{ border: 0, padding: 0, margin: '12px 0' }}>
          <legend className="stat-label">Show it when the reason is</legend>
          <div className="row" style={{ flexWrap: 'wrap', gap: 12 }}>
            {reasons.map((r) => <label key={r.value} className="check"><input type="checkbox" checked={form.reasons.includes(r.value)} onChange={() => flip(r.value)} /> {r.label}</label>)}
          </div>
          <p className="muted small">Leave all unticked to show it for any reason.</p>
        </fieldset>
        {form.offer_type === 'downgrade' && <p className="muted small">Only shown when the plan bills on the same schedule, has a price in the customer’s currency and costs less than what they pay now.</p>}
        {form.offer_type === 'pause' && <p className="muted small">Billing stops during the pause and starts again by itself when it ends.</p>}
        <ErrorNotice message={problem} />
        <div className="form-actions"><button className="primary" disabled={busy}>Save offer</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
