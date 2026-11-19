import { FormEvent, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { SkeletonStats } from '@/components/Skeleton';
import SubscriptionsNav from '@/components/SubscriptionsNav';
import { toast } from '@/components/Toast';
import { formatDate, getBaseCurrency, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Segmented from '@/components/ui/Segmented';
import s from '@/styles/subscriptions.module.css';

export default function Coupons() {
  return <AppShell><CouponsApp /></AppShell>;
}

const couponLabel = (c: any) =>
  c.discount_type === 'percent' ? `${Number(c.percent_off)}% off` : `${money(c.amount_off, c.currency)} off`;

const couponDuration = (c: any) =>
  c.duration === 'once' ? 'First bill only' : c.duration === 'forever' ? 'Every bill' : `${c.duration_periods} bill${c.duration_periods === 1 ? '' : 's'}`;

function CouponsApp() {
  const canEdit = useAccount()?.canEdit;
  const [coupons, setCoupons] = useState<any[] | null>(null);
  const [error, setError] = useState('');
  const [creating, setCreating] = useState(false);
  const [viewing, setViewing] = useState<any>(null);
  const [q, setQ] = useState('');
  const [show, setShow] = useState<'on' | 'off' | 'all'>('all');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setCoupons(await rpc<any[]>('billing', 'list_coupons'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const setActive = (c: any, active: boolean) => run(async () => {
    try {
      await rpc('billing', 'set_coupon_active', { p_id: c.id, p_active: active });
      await load();
      toast.success(active ? 'Coupon switched on' : 'Coupon switched off', {
        detail: active ? `${c.code} can be added to subscriptions again.` : `${c.code} can’t be added any more. Subscriptions that already have it keep their discount.`,
        action: { label: 'Undo', onClick: () => setActive(c, !active) }
      });
    } catch (err: any) {
      toast.error('Could not change the coupon', { detail: err.message });
    }
  });

  const list = coupons || [];
  const shown = list.filter((c) => (show === 'all' || (show === 'on') === !!c.is_active) && `${c.code} ${c.name}`.toLowerCase().includes(q.trim().toLowerCase()));
  const soon = new Date(Date.now() + 14 * 864e5).toISOString().slice(0, 10);
  const expiring = list.filter((c) => c.is_active && c.valid_until && c.valid_until <= soon);
  const maxed = list.filter((c) => c.is_active && c.max_redemptions && Number(c.redemptions) >= 0.9 * Number(c.max_redemptions));
  const live = list.reduce((sum, c) => sum + Number(c.live || 0), 0);

  return (
    <div className="stack">
      <SubscriptionsNav />
      <div className="page-head">
        <div>
          <h1>Coupons</h1>
          <p className="muted">Take a percent or a set amount off a subscription’s bills, for one bill, a few, or for good.</p>
        </div>
        {canEdit && <button className="primary" onClick={() => setCreating(true)}><Icon name="plus" size={16} /> New coupon</button>}
      </div>

      <ErrorNotice title="Could not load coupons" message={error} onRetry={load} />
      <p className="sr-only" role="status" aria-live="polite">{list.length} {list.length === 1 ? 'coupon' : 'coupons'} shown</p>

      {!coupons ? (error ? null : <SkeletonStats count={3} />) : list.length === 0 ? (
        <div className="card">
          <EmptyState icon="money" title="No coupons yet" line="Make a code like WELCOME10, then add it to a subscription to discount its next bills."
            action={canEdit ? { label: 'New coupon', onClick: () => setCreating(true) } : undefined} />
        </div>
      ) : (
        <>
          <div className="stats">
            <div className="card"><span className="muted small">Switched on</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{list.filter((c) => c.is_active).length}</strong></div>
            <div className="card"><span className="muted small">Times used</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{list.reduce((sum, c) => sum + Number(c.redemptions || 0), 0)}</strong></div>
            <div className="card"><span className="muted small">Discounting now</span><strong style={{ display: 'block', fontSize: 'var(--text-xl)' }}>{live} subscription{live === 1 ? '' : 's'}</strong></div>
          </div>
          {(expiring.length > 0 || maxed.length > 0) && (
            <div className={`card ${s.attention}`} role="note" aria-label="Needs attention">
              <strong>Needs attention</strong>
              <ul>
                {expiring.length > 0 && <li>{expiring.map((c) => c.code).join(', ')} {expiring.length === 1 ? 'stops' : 'stop'} working within 14 days.</li>}
                {maxed.length > 0 && <li>{maxed.map((c) => c.code).join(', ')} {maxed.length === 1 ? 'is' : 'are'} at 90% or more of {maxed.length === 1 ? 'its' : 'their'} use limit.</li>}
              </ul>
            </div>
          )}
          <div className="card table-wrap">
            <div className={s.listBar}>
              <label className={s.search}><span className="sr-only">Search coupons</span>
                <input type="search" placeholder="Search code or name" value={q} onChange={(e) => setQ(e.target.value)} /></label>
              <Segmented label="Show coupons" size="sm" value={show} onChange={setShow} options={[
                { value: 'all', label: `All ${list.length}` }, { value: 'on', label: `On ${list.filter((c) => c.is_active).length}` }, { value: 'off', label: `Off ${list.filter((c) => !c.is_active).length}` }]} />
            </div>
            {shown.length === 0 ? <EmptyState compact icon="search" title="No coupons match" line="Try another search or show all." action={{ label: 'Clear filters', onClick: () => { setQ(''); setShow('all'); } }} /> : (
            <table className={s.collapse}>
              <thead><tr><th>Code</th><th>Discount</th><th className={s.lo}>Lasts</th><th className="num">Used</th><th className={s.lo}>Good until</th><th>Status</th><th /></tr></thead>
              <tbody>
                {shown.map((c) => (
                  <tr key={c.id} tabIndex={0} aria-label={`Open coupon ${c.code}`} style={{ cursor: 'pointer' }}
                    onClick={(e) => { if (!(e.target as HTMLElement).closest('button, a')) setViewing(c); }}
                    onKeyDown={(e) => { if ((e.key === 'Enter' || e.key === ' ') && e.target === e.currentTarget) { e.preventDefault(); setViewing(c); } }}>
                    <td className="wrap"><strong>{c.code}</strong><div className="muted small">{c.name}</div></td>
                    <td>{couponLabel(c)}</td>
                    <td className={s.lo}>{couponDuration(c)}</td>
                    <td className="num">{c.redemptions}{c.max_redemptions ? ` of ${c.max_redemptions}` : ''}{Number(c.live) > 0 && <div className="muted small">{c.live} running</div>}</td>
                    <td className={s.lo}>{c.valid_until ? formatDate(c.valid_until) : <span className="muted">No end</span>}</td>
                    <td>{c.is_active ? <span className="badge active">On</span> : <span className="badge archived">Off</span>}</td>
                    <td>{canEdit && <div className="row-actions"><button type="button" className="small ghost" disabled={busy} onClick={() => setActive(c, !c.is_active)}>{c.is_active ? 'Switch off' : 'Switch on'}</button></div>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            )}
          </div>
        </>
      )}
      <Drawer open={!!viewing} title={viewing?.code} subtitle={viewing?.name} onClose={() => setViewing(null)}
        footer={viewing && canEdit && <button type="button" className="primary" disabled={busy} onClick={() => { setActive(viewing, !viewing.is_active); setViewing(null); }}>{viewing.is_active ? 'Switch off' : 'Switch on'}</button>}>
        {viewing && (
          <dl className="stack">
            <div><dt className="muted small">Discount</dt><dd>{couponLabel(viewing)}</dd></div>
            <div><dt className="muted small">Lasts</dt><dd>{couponDuration(viewing)}</dd></div>
            <div><dt className="muted small">Used</dt><dd>{viewing.redemptions}{viewing.max_redemptions ? ` of ${viewing.max_redemptions}` : ''}{Number(viewing.live) > 0 ? `, ${viewing.live} running` : ''}</dd></div>
            <div><dt className="muted small">Good until</dt><dd>{viewing.valid_until ? formatDate(viewing.valid_until) : 'No end'}</dd></div>
            <div><dt className="muted small">Status</dt><dd>{viewing.is_active ? 'On' : 'Off'}</dd></div>
          </dl>
        )}
      </Drawer>

      {creating && <CouponForm onClose={() => setCreating(false)} onSaved={load} />}
    </div>
  );
}

function CouponForm({ onClose, onSaved }: { onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    code: '', name: '', discount_type: 'percent', percent_off: '', amount_off: '', currency: getBaseCurrency() || 'USD',
    duration: 'once', duration_periods: '3', max_redemptions: '', valid_until: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof form) => (e: { target: { value: string } }) => setForm({ ...form, [key]: e.target.value });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const saved: any = await rpc('billing', 'save_coupon', { p_data: form });
        toast.success('Coupon ready', { detail: `Add ${saved.code} to a subscription from its page.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title="New coupon" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Code<input required maxLength={40} value={form.code} onChange={(e) => setForm({ ...form, code: e.target.value.toUpperCase().replace(/\s/g, '') })} placeholder="WELCOME10" /></label>
          <label>Name<input required maxLength={120} value={form.name} onChange={set('name')} placeholder="Welcome discount" /></label>
          <label>Kind of discount
            <select value={form.discount_type} onChange={set('discount_type')}>
              <option value="percent">Percent off</option>
              <option value="fixed">Set amount off</option>
            </select>
          </label>
          {form.discount_type === 'percent' ? (
            <label>Percent off<input type="number" required min="0.01" max="100" step="0.01" value={form.percent_off} onChange={set('percent_off')} placeholder="10" /></label>
          ) : (
            <>
              <label>Amount off<input type="number" required min="0.01" step="0.01" value={form.amount_off} onChange={set('amount_off')} /></label>
              <label>Currency<input required maxLength={3} value={form.currency} onChange={(e) => setForm({ ...form, currency: e.target.value.toUpperCase() })} /></label>
            </>
          )}
          <label>How long
            <select value={form.duration} onChange={set('duration')}>
              <option value="once">First bill only</option>
              <option value="repeating">A number of bills</option>
              <option value="forever">Every bill</option>
            </select>
          </label>
          {form.duration === 'repeating' && <label>Number of bills<input type="number" required min="1" max="120" value={form.duration_periods} onChange={set('duration_periods')} /></label>}
          <label>Most times it can be used (optional)<input type="number" min="1" value={form.max_redemptions} onChange={set('max_redemptions')} placeholder="No limit" /></label>
          <label>Can be added until (optional)<input type="date" value={form.valid_until} onChange={set('valid_until')} /></label>
        </div>
        <p className="muted">The discount shows on each invoice as its own line, and tax is worked out on the lower amount.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button disabled={busy} className="primary">Create coupon</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
