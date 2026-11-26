import { FormEvent, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import { Facts, rowOpener } from '@/components/AccountingKit';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import Modal from '@/components/Modal';
import { Attention, Badge, Failed, FilterBar, KIND_LABEL, Loading, PartnersPage, cash, matches, pct, portalUrl, useData, useQueryFilter } from '@/components/PartnersKit';
import Segmented from '@/components/ui/Segmented';
import { toast } from '@/components/Toast';
import { RegisterForm } from '@/components/PartnersForms';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import s from '@/styles/partners.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function PartnersList() {
  return <AppShell><PartnersApp /></AppShell>;
}

const blank = (value: any) => (value === null || value === undefined ? '' : String(value));

function PartnersApp() {
  const account = useAccount();
  const canEdit = !!account?.canEdit;
  const { data, error, load } = useData<any>('market', 'partner_data');
  const [editing, setEditing] = useState<any | null>(null);
  const [tier, setTier] = useState<any | null>(null);
  const [rate, setRate] = useState(false);
  const [registerFor, setRegisterFor] = useState<any | null>(null);
  const [sharing, setSharing] = useState<any | null>(null);
  const [peek, setPeek] = useState<any>(null);
  const { run } = useSubmit();
  const [status, setStatus] = useQueryFilter<'all' | 'active' | 'paused' | 'ended'>('status', ['all', 'active', 'paused', 'ended'], 'all');
  const [search, setSearch] = useState('');

  const line = 'Resellers, referral partners and agencies, their tiers and what they earn.';
  const add = <button className="primary" onClick={() => setEditing({})}><Icon name="plus" size={16} /> Add partner</button>;
  if (error) return <PartnersPage title="Partners" line={line}><Failed what="Partners" error={error} retry={load} /></PartnersPage>;
  if (!data) return <PartnersPage title="Partners" line={line} actions={add}><Loading stats={0} columns={7} /></PartnersPage>;
  const cur = data.currency;
  const all: any[] = data.partners;
  const statusCount = (st: string) => all.filter((p) => st === 'all' || p.status === st).length;
  const shown = all.filter((p) => (status === 'all' || p.status === status) && matches(search, p.name, p.contact_name, p.tier, KIND_LABEL[p.kind]));
  const withPending = all.filter((p) => Number(p.pending) > 0);
  const due = all.reduce((sum, p) => sum + Number(p.due || 0), 0);
  const portalOff = all.filter((p) => p.status === 'active' && !p.portal_enabled);
  const clear = () => { setStatus('all'); setSearch(''); };

  const removeTier = (row: any) => run(async () => {
    if (!(await confirmDialog(`Delete the ${row.name} tier?`))) return;
    try {
      await rpc('market', 'delete_tier', { p_tier: row.id });
      toast.success('Tier deleted');
      await load();
    } catch (err: any) {
      toast.error('Tier wasn’t deleted', { detail: err.message });
    }
  });
  const removeRate = (row: any) => run(async () => {
    try {
      await rpc('market', 'delete_product_rate', { p_rate: row.id });
      toast.success('Product rate removed', { detail: `${row.who} goes back to their usual rate on ${row.item}` });
      await load();
    } catch (err: any) {
      toast.error('Rate wasn’t removed', { detail: err.message });
    }
  });

  return (
    <PartnersPage title="Partners" line={line} actions={add}>
      {data.partners.length === 0 ? (
        <div className="card">
          <EmptyState icon="crm" title="No partners yet" line={data.tiers.length ? 'Add your first partner. They get a private link to register deals and follow their commission.' : 'Start with a tier (for example Gold at 15%), then add your first partner.'}
            action={canEdit ? (data.tiers.length ? { label: 'Add partner', onClick: () => setEditing({}) } : { label: 'Add a tier', onClick: () => setTier({}) }) : undefined} />
        </div>
      ) : (
        <>
        <Attention clear="No deals waiting, no commission due and every active partner can reach their portal."
          items={[
            ...(withPending.length ? [{ key: 'pending', badge: 'To review', tone: 'pending', href: '/dashboard/partners/registrations', action: 'Review deals',
              text: <>{withPending.reduce((n, p) => n + Number(p.pending), 0)} deals from {withPending.length} {withPending.length === 1 ? 'partner' : 'partners'} are waiting for a decision.</> }] : []),
            ...(due > 0 ? [{ key: 'due', badge: 'Commission due', tone: 'due', href: '/dashboard/partners/commissions', action: 'Open commissions',
              text: <>{cash(due, cur)} of commission is due to partners.</> }] : []),
            ...(portalOff.length ? [{ key: 'portal', badge: 'Portal off', tone: 'inactive',
              text: <>{portalOff.map((p) => p.name).slice(0, 3).join(', ')}{portalOff.length > 3 ? ` and ${portalOff.length - 3} more` : ''} can’t register deals because their portal is off.</> }] : [])
          ]} />
        <FilterBar search={search} onSearch={setSearch} placeholder="Name, contact or tier" active={status !== 'all' || !!search} onClear={clear} shown={shown.length} noun={['partner', 'partners']}>
          <Segmented label="Status" value={status} onChange={setStatus}
            options={(['all', 'active', 'paused', 'ended'] as const).map((st) => ({ value: st, label: `${st === 'all' ? 'All' : st[0].toUpperCase() + st.slice(1)} · ${statusCount(st)}` }))} />
        </FilterBar>
        {shown.length === 0 ? (
          <div className="card"><EmptyState compact icon="search" title="No partners match" line="Try another name or status." action={{ label: 'Clear filters', onClick: clear }} /></div>
        ) : (
        <div className={`card table-wrap ${s.touch}`}>
          <table>
            <thead>
              <tr><th>Partner</th><th className={s.hideSm}>Tier and rate</th><th>Status</th><th className={`num ${s.hideSm}`}>Deals</th><th className={`num ${s.hideSm}`}>Revenue</th><th className="num">Commission due</th><th><span className="sr-only">Actions</span></th></tr>
            </thead>
            <tbody>
              {shown.map((p: any) => (
                <tr key={p.id} {...rowOpener(() => setPeek(p))} tabIndex={0} aria-label={`Open ${p.name}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(p); } }}>
                  <td>
                    <strong>{p.name}</strong>
                    <div className={s.sub}>{KIND_LABEL[p.kind]}{p.contact_name ? ` · ${p.contact_name}` : ''}</div>
                  </td>
                  <td className={s.hideSm}>
                    {p.tier || 'No tier'} · {pct(p.effective_pct)}
                    <div className={s.sub}>{p.commission_basis === 'deal' ? 'On the won deal value' : `On paid invoices${p.attribution_months ? ` for ${p.attribution_months} months` : ''}`}</div>
                  </td>
                  <td><Badge status={p.status} />{!p.portal_enabled && <div className={s.sub}>Portal off</div>}</td>
                  <td className={`num ${s.hideSm}`}>{p.approved}{Number(p.pending) > 0 && <div className={s.sub}><span className="badge pending">{p.pending} pending</span></div>}</td>
                  <td className={`num ${s.hideSm}`}>{cash(p.revenue, cur)}</td>
                  <td className="num">{cash(p.due, cur)}<div className={s.sub}>{cash(p.earned, cur)} earned</div></td>
                  <td>
                    <div className="row-actions">
                      <button className="small always" onClick={() => setSharing(p)} aria-label={`Portal link for ${p.name}`}>Portal link</button>
                      {canEdit && p.status === 'active' && <button className="small" onClick={() => setRegisterFor(p)} aria-label={`Register a deal for ${p.name}`}>Register deal</button>}
                      {canEdit && <button className="small" onClick={() => setEditing(p)} aria-label={`Edit ${p.name}`}>Edit</button>}
                    </div>
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.name} subtitle={peek ? KIND_LABEL[peek.kind] : ''} onClose={() => setPeek(null)}
            footer={peek ? <>
              <button onClick={() => { setSharing(peek); setPeek(null); }}>Portal link</button>
              {canEdit && peek.status === 'active' && <button onClick={() => { setRegisterFor(peek); setPeek(null); }}>Register deal</button>}
              {canEdit && <button className="primary" onClick={() => { setEditing(peek); setPeek(null); }}>Edit</button>}
            </> : undefined}>
            {peek && <Facts items={[
              ['Contact', peek.contact_name],
              ['Tier and rate', `${peek.tier || 'No tier'} · ${pct(peek.effective_pct)}`],
              ['Status', <Badge status={peek.status} />],
              ['Portal', peek.portal_enabled ? 'On' : 'Off'],
              ['Deals', `${peek.approved}${Number(peek.pending) > 0 ? ` (${peek.pending} pending)` : ''}`],
              ['Revenue', cash(peek.revenue, cur)],
              ['Commission due', cash(peek.due, cur)],
              ['Earned', cash(peek.earned, cur)],
            ]} />}
          </Drawer>
        </div>
        )}
        </>
      )}

      <div className={s.grid2}>
        <div className="card">
          <div className={s.cardHead}><h2>Tiers</h2>{canEdit && <button className="small" onClick={() => setTier({})}><Icon name="plus" size={14} /> Add tier</button>}</div>
          {data.tiers.length === 0 ? <EmptyState compact icon="star" title="No tiers yet" line="Tiers set a commission rate for a group of partners, like Gold 15% and Silver 10%." /> : (
            <div className={s.rows}>
              {data.tiers.map((t: any) => (
                <div key={t.id} className={s.row}>
                  <div className={s.rowMain}><strong>{t.name}</strong><span className={s.sub}>{t.partners} {Number(t.partners) === 1 ? 'partner' : 'partners'}</span></div>
                  <div className={s.actions}>
                    <span className={s.num}>{pct(t.commission_pct)}</span>
                    {canEdit && <button className="small ghost" onClick={() => setTier(t)}>Edit</button>}
                    {canEdit && Number(t.partners) === 0 && <button className="small ghost danger" onClick={() => removeTier(t)} aria-label={`Delete the ${t.name} tier`}>Delete</button>}
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
        <div className="card">
          <div className={s.cardHead}><h2>Rates for one product</h2>{canEdit && data.items.length > 0 && (data.partners.length > 0 || data.tiers.length > 0) && <button className="small" onClick={() => setRate(true)}><Icon name="plus" size={14} /> Add rate</button>}</div>
          {data.product_rates.length === 0 ? <EmptyState compact icon="item" title="Same rate on every product" line="Pay more or less on one product, for one partner or a whole tier. It applies to that product's invoice lines." /> : (
            <div className={s.rows}>
              {data.product_rates.map((r: any) => (
                <div key={r.id} className={s.row}>
                  <div className={s.rowMain}><strong>{r.item}</strong><span className={s.sub}>{r.who}</span></div>
                  <div className={s.actions}>
                    <span className={s.num}>{pct(r.commission_pct)}</span>
                    {canEdit && <button className="small ghost" onClick={async () => (await confirmDialog(`Remove the ${pct(r.commission_pct)} rate on ${r.item} for ${r.who}?`)) && removeRate(r)} aria-label={`Remove the rate on ${r.item} for ${r.who}`}>Remove</button>}
                  </div>
                </div>
              ))}
            </div>
          )}
        </div>
      </div>

      {editing && <PartnerForm partner={editing.id ? editing : null} tiers={data.tiers} onClose={() => setEditing(null)} onSaved={load} />}
      {tier && <TierForm tier={tier.id ? tier : null} onClose={() => setTier(null)} onSaved={load} />}
      {rate && <RateForm data={data} onClose={() => setRate(false)} onSaved={load} />}
      {registerFor && <RegisterForm partner={registerFor} onClose={() => setRegisterFor(null)} onSaved={load} />}
      {sharing && <PortalLink partner={sharing} canEdit={canEdit} onClose={() => setSharing(null)} onSaved={load} />}
    </PartnersPage>
  );
}

function PartnerForm({ partner, tiers, onClose, onSaved }: { partner: any | null; tiers: any[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: blank(partner?.name), kind: partner?.kind || 'reseller', tier_id: blank(partner?.tier_id ?? tiers[0]?.id), status: partner?.status || 'active',
    contact_name: blank(partner?.contact_name), email: blank(partner?.email), phone: blank(partner?.phone), website: blank(partner?.website),
    commission_pct: blank(partner?.commission_pct), commission_basis: partner?.commission_basis || 'invoice',
    attribution_months: blank(partner?.attribution_months), portal_enabled: partner ? !!partner.portal_enabled : true, notes: blank(partner?.notes)
  });
  const [error, setError] = useState('');
  const set = (key: string, value: any) => setForm((current) => ({ ...current, [key]: value }));
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_partner', { p_partner: partner?.id || null, p_data: form });
        toast.success(partner ? 'Partner saved' : 'Partner added', { detail: partner ? form.name : `Share ${form.name}’s portal link so they can register deals` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={partner ? 'Edit partner' : 'Add partner'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label style={{ gridColumn: '1 / -1' }}>Name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="e.g. Brewline Distributors" /></label>
          <label>Type
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="reseller">Reseller</option>
              <option value="referral">Referral partner</option>
              <option value="agency">Agency</option>
            </select>
          </label>
          <label>Tier
            <select value={form.tier_id} onChange={(e) => set('tier_id', e.target.value)}>
              <option value="">No tier</option>
              {tiers.map((t) => <option key={t.id} value={t.id}>{t.name} ({pct(t.commission_pct)})</option>)}
            </select>
          </label>
          <label>Own commission %<input type="number" min="0" max="100" step="0.01" value={form.commission_pct} onChange={(e) => set('commission_pct', e.target.value)} placeholder={form.tier_id ? 'Use the tier rate' : 'Required without a tier'} /></label>
          <label>Paid on
            <select value={form.commission_basis} onChange={(e) => set('commission_basis', e.target.value)}>
              <option value="invoice">Paid invoices from their customers</option>
              <option value="deal">The won deal value, once</option>
            </select>
          </label>
          {form.commission_basis === 'invoice' && <label>Months of invoices<input type="number" min="1" max="60" value={form.attribution_months} onChange={(e) => set('attribution_months', e.target.value)} placeholder="Company setting" /></label>}
          <label>Status
            <select value={form.status} onChange={(e) => set('status', e.target.value)}>
              <option value="active">Active</option>
              <option value="paused">Paused (can’t register deals)</option>
              <option value="ended">Ended (portal closed)</option>
            </select>
          </label>
          <label>Contact name<input maxLength={160} value={form.contact_name} onChange={(e) => set('contact_name', e.target.value)} /></label>
          <label>Email<input type="email" maxLength={254} value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={40} value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Website<input maxLength={300} value={form.website} onChange={(e) => set('website', e.target.value)} /></label>
          {partner && <label className={s.inlineCheck} style={{ gridColumn: '1 / -1' }}><input type="checkbox" checked={form.portal_enabled} onChange={(e) => set('portal_enabled', e.target.checked)} /> Portal link works</label>}
          <label style={{ gridColumn: '1 / -1' }}>Notes<textarea rows={3} maxLength={2000} value={form.notes} onChange={(e) => set('notes', e.target.value)} /></label>
        </div>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{partner ? 'Save' : 'Add partner'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TierForm({ tier, onClose, onSaved }: { tier: any | null; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: blank(tier?.name), commission_pct: blank(tier?.commission_pct) });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('market', 'save_tier', { p_tier: tier?.id || null, p_data: form });
        toast.success(tier ? 'Tier saved' : 'Tier added', { detail: `${form.name} at ${pct(form.commission_pct)}` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={tier ? 'Edit tier' : 'Add tier'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={60} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} placeholder="Gold" /></label>
          <label>Commission %<input required type="number" min="0" max="100" step="0.01" value={form.commission_pct} onChange={(e) => setForm({ ...form, commission_pct: e.target.value })} /></label>
        </div>
        {tier && <p className="muted small">New commission uses the new rate. Commission already worked out stays as it was.</p>}
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>{tier ? 'Save' : 'Add tier'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function RateForm({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [who, setWho] = useState(data.partners[0] ? `p:${data.partners[0].id}` : `t:${data.tiers[0]?.id}`);
  const [item, setItem] = useState(data.items[0]?.id || '');
  const [rate, setRate] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const [kind, id] = who.split(':');
        await rpc('market', 'save_product_rate', { p_data: { partner_id: kind === 'p' ? id : null, tier_id: kind === 't' ? id : null, item_id: item, commission_pct: rate } });
        toast.success('Product rate saved');
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title="Rate for one product" onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>For
            <select value={who} onChange={(e) => setWho(e.target.value)}>
              {data.partners.length > 0 && <optgroup label="Partner">{data.partners.map((p: any) => <option key={p.id} value={`p:${p.id}`}>{p.name}</option>)}</optgroup>}
              {data.tiers.length > 0 && <optgroup label="Everyone on a tier">{data.tiers.map((t: any) => <option key={t.id} value={`t:${t.id}`}>{t.name} tier</option>)}</optgroup>}
            </select>
          </label>
          <label>Product
            <select value={item} onChange={(e) => setItem(e.target.value)}>
              {data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}
            </select>
          </label>
          <label>Commission %<input required type="number" min="0" max="100" step="0.01" value={rate} onChange={(e) => setRate(e.target.value)} /></label>
        </div>
        <p className="muted small">A partner’s own product rate wins over their tier’s. Lines without a product use the partner’s usual rate.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save rate</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function PortalLink({ partner, canEdit, onClose, onSaved }: { partner: any; canEdit: boolean; onClose: () => void; onSaved: () => void }) {
  const [token, setToken] = useState<string>(partner.portal_token);
  const url = portalUrl(token);
  const { busy, run } = useSubmit();
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(url);
      toast.success('Link copied', { detail: `Send it to ${partner.contact_name || partner.name}` });
    } catch {
      toast.error('Couldn’t copy', { detail: 'Select the link and copy it by hand' });
    }
  };
  const renew = () => run(async () => {
    if (!(await confirmDialog('Make a new link? The old one stops working straight away.'))) return;
    try {
      const fresh = await rpc<string>('market', 'new_portal_link', { p_partner: partner.id });
      setToken(fresh);
      toast.success('New link made', { detail: 'The old link no longer works' });
      onSaved();
    } catch (err: any) {
      toast.error('No new link', { detail: err.message });
    }
  });
  return (
    <Modal title={`${partner.name} portal`} onClose={onClose}>
      <p className="muted" style={{ marginTop: 0 }}>Anyone with this link can see {partner.name}’s registered deals and commission, and register new deals. Treat it like a password.</p>
      <div className={s.copyRow}>
        <input readOnly value={url} onFocus={(e) => e.target.select()} aria-label="Portal link" />
        <button className="primary always" onClick={copy}><Icon name="copy" size={15} /> Copy</button>
      </div>
      {!partner.portal_enabled && <p className="notice">The portal is switched off for this partner. Turn it on in Edit.</p>}
      <div className="form-actions">
        <a className="button always" href={url} target="_blank" rel="noreferrer"><Icon name="external" size={15} /> Open portal</a>
        {canEdit && <button type="button" onClick={renew} disabled={busy}>Make a new link</button>}
        <button type="button" className="always" onClick={onClose}>Close</button>
      </div>
    </Modal>
  );
}
