import { useCallback, useEffect, useState } from 'react';
import { PlatformPage } from '@/components/admin/PlatformGate';
import PartnerAgreement from '@/components/admin/PartnerAgreement';
import PartnerCommissions, { type CommissionLine } from '@/components/admin/PartnerCommissions';
import PartnerDeals, { type PartnerDeal } from '@/components/admin/PartnerDeals';
import PartnerLeadList, { type AdminLead } from '@/components/admin/PartnerLeadList';
import PartnerBatches from '@/components/admin/PartnerBatches';
import PartnerInbox from '@/components/admin/PartnerInbox';
import PartnerList from '@/components/admin/PartnerList';
import PartnerRules from '@/components/admin/PartnerRules';
import PartnerPayouts, { type PartnerPayout } from '@/components/admin/PartnerPayouts';
import { confirmDialog } from '@/components/ConfirmDialog';
import { rpc } from '@/lib/db';
import { type MoneyRow, money, total } from '@/lib/partnerMoney';
import type { Inbox } from '@/lib/partnerScale';
import { type DealWork, type Start, doneCount, steps } from '@/lib/partnerWork';

// Platform admin: worldwide distribution network. Distributors sign in on their own portal.
type Tier = { code: string; name: string; commission_pct: number; recurring_pct: number; min_annual_revenue: number; min_active_customers: number };
type Distributor = { id: string; company_name: string; email: string; home_country: string; tier: string; tier_locked?: boolean; status: string; countries: string[]; open_leads: number; won: number; last_activity_at: string | null };
type Settings = { enabled: boolean; feed_signups: boolean; route_leads: boolean; rescue_stale_days: number; dormant_days: number; auto_tier: boolean; accrue_commissions: boolean };
type Overview = {
  kpis: Record<string, number>;
  tiers: Tier[];
  settings: Settings;
  distributors: Distributor[];
  recruit_targets: { country: string; leads: number }[];
  // From migration 9470
  money?: MoneyRow[];
  deals?: PartnerDeal[];
  payouts?: PartnerPayout[];
  commissions?: CommissionLine[];
  log: { ran_at: string; action: string; detail: Record<string, unknown> }[];
};
// From migration 9510
type PartnerWork = { start: Record<string, Start>; no_payout: string[]; draft: string | null; published: { version: number; body: string; at: string } | null;
  deals: Record<string, DealWork>; leads: AdminLead[] };

const call = <T,>(name: string, params: Record<string, unknown> = {}) => rpc<T>('distribution', name, params, false);
const TABS = ['Needs you', 'Partners', 'Leads and deals', 'Money', 'Settings'] as const;
const EMPTY = { company_name: '', email: '', home_country: '', contact_name: '', tier: 'referral' };

export default function DistributionPage() {
  return <PlatformPage><Distribution /></PlatformPage>;
}

function Distribution() {
  const [data, setData] = useState<Overview | null>(null);
  const [work, setWork] = useState<PartnerWork | null>(null);
  // From migration 9540. Without it the page shows everything on one tab, as before.
  const [inbox, setInbox] = useState<Inbox | null>(null);
  const [tab, setTab] = useState<(typeof TABS)[number]>('Needs you');
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [form, setForm] = useState(EMPTY);
  const [territory, setTerritory] = useState<Record<string, string>>({});

  const load = useCallback(async () => {
    try { setData(await call<Overview>('admin_overview')); setError(''); }
    catch (e: any) { setError(e.message || 'Could not load the distribution network'); }
    // The page works without 9510
    setWork(await call<PartnerWork>('admin_partner_work').catch(() => null));
    // One failed answer must not close the tab someone is working in
    const next = await call<Inbox>('admin_inbox').catch(() => null);
    setInbox((before) => next ?? before);
  }, []);
  useEffect(() => { load(); }, [load]);

  // Leave done out when the action writes its own note
  const act = async (fn: () => Promise<unknown>, done?: string) => {
    try { setError(''); await fn(); if (done) setNote(done); await load(); return true; }
    catch (e: any) { setError(e.message || 'That did not work'); return false; }
  };

  if (error && !data) return <main className="page"><p role="alert">{error}</p></main>;
  if (!data) return <main className="page"><p>Loading…</p></main>;
  const k = data.kpis;
  const on = (name: (typeof TABS)[number]) => !inbox || tab === name;
  const waiting = inbox ? inbox.review_count + inbox.flag_count + inbox.intros + (inbox.emails.failed ? 1 : 0) + (inbox.agreement ? 0 : 1) : 0;

  return (
    <main className="page" style={{ width: '100%', minWidth: 0 }}>
      <h1>Distribution network</h1>
      <p className="muted">Resellers and distributors selling ErpJoy worldwide. The autopilot offers leads to partners every hour, and moves tiers every day at 03:15 UTC. Commission is recorded when a customer pays, and held for 30 days.</p>
      {error && <p role="alert">{error}</p>}
      {note && <p role="status">{note}</p>}

      <section className="kpis" style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit,minmax(150px,1fr))', gap: 12 }}>
        <Kpi label="Active distributors" value={k.active} />
        <Kpi label="Countries covered" value={k.countries} />
        <Kpi label="Waiting to approve" value={k.applied} />
        <Kpi label="Dormant" value={k.dormant} />
        <Kpi label="Leads not routed" value={k.unrouted} />
        <Kpi label="Open pipeline" value={money(k.pipeline)} />
        <Kpi label="Paid by customers in dollars, 12 months" value={money(k.won_12m)} />
        <Kpi label="Commission held" value={total(data.money || [], (r) => r.held)} />
        <Kpi label="Commission ready to pay" value={total(data.money || [], (r) => r.ready)} />
      </section>

      {inbox && <div className="tabs" role="tablist" style={{ margin: '16px 0' }}>{TABS.map((t) => (
        <button key={t} role="tab" aria-selected={tab === t} className={tab === t ? 'active' : ''} onClick={() => { setTab(t); setNote(''); setError(''); }}>{t}{t === 'Needs you' && waiting > 0 && ` (${waiting.toLocaleString()})`}</button>
      ))}</div>}
      {inbox && tab === 'Needs you' && <PartnerInbox inbox={inbox} act={act} call={call} />}
      {inbox && tab === 'Partners' && <PartnerList tiers={data.tiers} act={act} call={call} />}
      {inbox && tab === 'Money' && <PartnerBatches settings={inbox.settings} act={act} call={call} />}

      {on('Settings') && <section>
        <h2>Autopilot</h2>
        <Autopilot settings={data.settings} onSave={(s) => act(() => call('admin_save_settings', { p: s }), 'Autopilot settings saved')} />
        <div style={{ display: 'flex', gap: 8, marginTop: 8 }}>
          <button onClick={() => act(async () => {
            const r = await call<Record<string, number>>('run_autopilot', { p_force: true });
            setNote(`Ran now: ${r.routed} routed, ${r.rescued} rescued, ${r.dormant} dormant, ${r.tier_changes} tier changes, ${r.commissions} commissions`);
          })}>Run now</button>
          {!inbox && <button onClick={async () => {
            if (!(await confirmDialog('Make draft payouts from commission that is ready to pay?', { confirmLabel: 'Make drafts' }))) return;
            act(async () => { const n = await call<number>('admin_build_payouts'); setNote(`${n} draft payout${n === 1 ? '' : 's'} made. No money was sent.`); });
          }}>Build payouts</button>}
        </div>
      </section>}
      {inbox && tab === 'Settings' && <PartnerRules settings={inbox.settings} onSave={(p) => act(() => call('admin_scale_settings', { p }), 'Rules saved')} />}

      {on('Leads and deals') && data.recruit_targets.length > 0 && (
        <section>
          <h2>Where to recruit next</h2>
          <p className="muted">Countries with leads waiting and no active distributor.</p>
          <ul>{data.recruit_targets.map((r) => <li key={r.country}><b>{r.country}</b> — {r.leads} leads waiting</li>)}</ul>
        </section>
      )}

      {!inbox && <section>
        <h2>Distributors</h2>
        <div style={{ overflowX: 'auto' }}><table>
          <thead><tr><th>Company</th><th>Home</th><th>Tier</th><th>Status</th>{work && <th>Ready</th>}<th>Territories</th><th>Open leads</th><th>Customers paid ($)</th><th /></tr></thead>
          <tbody>
            {data.distributors.length === 0 && <tr><td colSpan={9}>No distributors yet. Add the first one below.</td></tr>}
            {data.distributors.map((d) => (
              <tr key={d.id}>
                <td>{d.company_name}<br /><small className="muted">{d.email}</small></td>
                <td>{d.home_country}</td>
                <td>
                  {d.tier_locked === undefined ? data.tiers.find((t) => t.code === d.tier)?.name || d.tier : (
                    <select aria-label={`Tier for ${d.company_name}`} value={d.tier_locked ? d.tier : ''} style={{ minWidth: 210 }}
                      onChange={(e) => act(() => call('admin_set_tier', { p_id: d.id, p_tier: e.target.value || null }), `Tier saved for ${d.company_name}`)}>
                      <option value="">Automatic{d.tier_locked ? '' : ` (${data.tiers.find((t) => t.code === d.tier)?.name || d.tier})`}</option>
                      {data.tiers.map((t) => <option key={t.code} value={t.code}>Agreed: {t.name}</option>)}
                    </select>
                  )}
                </td>
                <td>{d.status}</td>
                {work && <td>{work.start[d.id] ? <Ready start={work.start[d.id]} /> : '—'}</td>}
                <td>
                  {d.countries.join(', ') || '—'}
                  <form style={{ display: 'flex', gap: 8, minWidth: 170 }} onSubmit={(e) => { e.preventDefault(); act(() => call('admin_add_territory', { p_distributor: d.id, p_country: territory[d.id] || '', p_exclusive: false }), 'Territory added'); }}>
                    <input aria-label="Add country" placeholder="AE" maxLength={2} size={3} value={territory[d.id] || ''} onChange={(e) => setTerritory({ ...territory, [d.id]: e.target.value.toUpperCase() })} />
                    <button type="submit">Add</button>
                  </form>
                </td>
                <td>{d.open_leads}</td>
                <td>{money(d.won)}</td>
                <td>
                  {d.status !== 'active' && <button onClick={() => act(() => call('admin_set_status', { p_id: d.id, p_status: 'active' }), `${d.company_name} is active`)}>Approve</button>}
                  {d.status === 'active' && <button onClick={() => act(() => call('admin_set_status', { p_id: d.id, p_status: 'paused' }), `${d.company_name} paused`)}>Pause</button>}
                  {['applied', 'vetting'].includes(d.status) && <button onClick={() => act(() => call('admin_set_status', { p_id: d.id, p_status: 'rejected' }), `${d.company_name} rejected`)}>Reject</button>}
                </td>
              </tr>
            ))}
          </tbody>
        </table></div>
      </section>}

      {on('Leads and deals') && work && <PartnerLeadList leads={work.leads} />}
      {on('Leads and deals') && data.deals && <PartnerDeals deals={data.deals} work={work?.deals} onLink={(deal, tenant, company) => act(() => call('admin_link_deal', { p_deal: deal, p_tenant: tenant }), `Linked to ${company}`)} />}
      {on('Money') && data.commissions && <PartnerCommissions lines={data.commissions} onCancel={(id, reason) => act(() => call('admin_cancel_commission', { p_id: id, p_reason: reason }), 'Commission cancelled')} />}
      {on('Money') && data.payouts && <PartnerPayouts payouts={data.payouts} waiting={work?.no_payout}
        howToPay={work ? (id) => call<any>('admin_payout_details', { p_payout: id }).catch((e: any) => { setError(e.message || 'Could not load the details'); return null; }) : undefined}
        onStart={(p) => act(() => call('admin_lock_payout', { p_id: p.id, p_amount: p.amount }), 'Payment started. The amount is locked.')}
        onNotSent={(id) => act(() => call('admin_unlock_payout', { p_id: id }), 'Payout taken back. Build payouts again when you are ready.')}
        onPaid={(id) => act(() => call('admin_mark_payout_paid', { p_id: id }), 'Payout marked as paid')} />}

      {on('Settings') && work && <PartnerAgreement draft={work.draft} published={work.published}
        onSave={(body, publish) => act(() => call('admin_agreement_save', { p_body: body, p_publish: publish }), publish ? 'Agreement published' : 'Draft saved')} />}

      {on('Partners') && <section>
        <h2>Add a distributor</h2>
        <form onSubmit={(e) => { e.preventDefault(); act(() => call('admin_save_distributor', { p: form }), 'Distributor added').then(() => setForm(EMPTY)); }}
          style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit,minmax(180px,1fr))', gap: 8 }}>
          <label>Company<input required value={form.company_name} onChange={(e) => setForm({ ...form, company_name: e.target.value })} /></label>
          <label>Contact<input value={form.contact_name} onChange={(e) => setForm({ ...form, contact_name: e.target.value })} /></label>
          <label>Email<input required type="email" value={form.email} onChange={(e) => setForm({ ...form, email: e.target.value })} /></label>
          <label>Home country<input required maxLength={2} placeholder="GB" value={form.home_country} onChange={(e) => setForm({ ...form, home_country: e.target.value.toUpperCase() })} /></label>
          <label>Tier<select value={form.tier} onChange={(e) => setForm({ ...form, tier: e.target.value })}>{data.tiers.map((t) => <option key={t.code} value={t.code}>{t.name}</option>)}</select></label>
          <button type="submit" style={{ alignSelf: 'end' }}>Add</button>
        </form>
      </section>}

      {on('Settings') && <section>
        <h2>Tiers</h2>
        <table>
          <thead><tr><th>Tier</th><th>First-year commission</th><th>Recurring</th><th>Needs revenue (12m)</th><th>Needs customers</th></tr></thead>
          <tbody>{data.tiers.map((t) => (
            <tr key={t.code}><td>{t.name}</td><td>{t.commission_pct}%</td><td>{t.recurring_pct}%</td><td>{money(t.min_annual_revenue)}</td><td>{t.min_active_customers}</td></tr>
          ))}</tbody>
        </table>
      </section>}

      {on('Settings') && <section>
        <h2>Autopilot log</h2>
        <ul>{data.log.map((l, i) => <li key={i}><small>{new Date(l.ran_at).toLocaleString()}</small> — {l.action.replace('_', ' ')} {l.action === 'run' ? JSON.stringify(l.detail) : ''}</li>)}</ul>
      </section>}
    </main>
  );
}

function Ready({ start }: { start: Start }) {
  const next = steps(start).find((s) => !s.done);
  return <>{doneCount(start)} of {steps(start).length}{next && <><br /><small className="muted">Next: {next.title}</small></>}</>;
}

function Kpi({ label, value }: { label: string; value: number | string }) {
  return <div className="card" style={{ padding: 12 }}><div className="muted" style={{ fontSize: 12 }}>{label}</div><div style={{ fontSize: 22, fontWeight: 600 }}>{value ?? 0}</div></div>;
}

function Autopilot({ settings, onSave }: { settings: Settings; onSave: (s: Settings) => void }) {
  const [s, setS] = useState(settings);
  useEffect(() => setS(settings), [settings]);
  const flag = (key: keyof Settings, label: string) => (
    <label><input type="checkbox" checked={Boolean(s[key])} onChange={(e) => setS({ ...s, [key]: e.target.checked })} /> {label}</label>
  );
  return (
    <form onSubmit={(e) => { e.preventDefault(); onSave(s); }} style={{ display: 'flex', flexWrap: 'wrap', gap: 16, alignItems: 'center' }}>
      {flag('enabled', 'Autopilot on')}
      {flag('route_leads', 'Route leads')}
      {flag('auto_tier', 'Move tiers')}
      {flag('accrue_commissions', 'Accrue commission')}
      {flag('feed_signups', 'Send new sign-ups to distributors')}
      <label>Partners have <input type="number" min={1} style={{ width: 60 }} value={s.rescue_stale_days} onChange={(e) => setS({ ...s, rescue_stale_days: Number(e.target.value) })} /> days to accept a lead</label>
      <label>Dormant after <input type="number" min={7} style={{ width: 60 }} value={s.dormant_days} onChange={(e) => setS({ ...s, dormant_days: Number(e.target.value) })} /> days</label>
      <button type="submit">Save</button>
    </form>
  );
}
