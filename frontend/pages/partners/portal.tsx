import { useCallback, useEffect, useState } from 'react';
import Head from 'next/head';
import Link from 'next/link';
import { DealContact, DealNextStep, LostDeal } from '@/components/partner/DealWorkCells';
import ShareLink from '@/components/partner/ShareLink';
import StartChecklist from '@/components/partner/StartChecklist';
import Team, { type Invite, Invites, type TeamData } from '@/components/partner/Team';
import { type LineStatus, type MoneyRow, day, lineStatus, money, payoutStatus, total } from '@/lib/partnerMoney';
import type { Kind } from '@/lib/partnerScale';
import { STAGE_NAMES, type Work, byNextStep, timeLeft } from '@/lib/partnerWork';
import { getSupabase } from '@/lib/supabase';

// Distributor portal: separate from the ERP. Sign in by email link, then see routed
// leads, register and move deals, and track commission and payouts.
type Portal = {
  me: { company_name: string; status: string; tier: string; commission_pct: number; recurring_pct: number; tier_locked?: boolean;
    next_tier: { name: string; min_annual_revenue: number; min_active_customers: number } | null;
    won_12m: number; customers_12m: number; countries: string[] };
  leads: { id: string; company_name: string; country: string; trade: string | null; est_value: number; status: string }[];
  deals: { id: string; customer_name: string; country: string; stage: string; annual_value: number; currency?: string; protected_until: string }[];
  money?: MoneyRow[];
  payments?: { id: string; customer: string; paid_on: string; rate_pct: number; amount: number; currency: string; payable_at: string; status: LineStatus; note?: string | null }[];
  payouts: { amount: number; currency: string; status: string; created_at: string }[];
  referral?: { code: string; signups: number; paying: number };
};

// Won is set by the customer's payment, never by hand (migration 9470)
const STAGES = ['registered', 'demo', 'proposal', 'lost'];
const db = () => getSupabase().schema('distribution');
const page: React.CSSProperties = { maxWidth: 960, margin: '32px auto', padding: 16, fontFamily: 'system-ui, sans-serif' };

export default function PartnerPortal() {
  const [signedIn, setSignedIn] = useState<boolean | null>(null);
  useEffect(() => {
    const sb = getSupabase();
    sb.auth.getSession().then(({ data }) => setSignedIn(Boolean(data.session)));
    const { data } = sb.auth.onAuthStateChange((_e, s) => setSignedIn(Boolean(s)));
    return () => data.subscription.unsubscribe();
  }, []);
  return (
    <main style={page}>
      <Head><title>ErpJoy partner portal</title></Head>
      {signedIn === null ? <p>Loading…</p> : signedIn ? <Dashboard /> : <SignIn />}
    </main>
  );
}

function SignIn() {
  const [email, setEmail] = useState('');
  const [sent, setSent] = useState(false);
  const [error, setError] = useState('');
  const send = async (e: React.FormEvent) => {
    e.preventDefault(); setError('');
    const { error: err } = await getSupabase().auth.signInWithOtp({
      email: email.trim(), options: { emailRedirectTo: `${window.location.origin}/partners/portal` } });
    if (err) setError(err.message); else setSent(true);
  };
  return (
    <>
      <h1>Partner portal</h1>
      {sent ? <p role="status">Check your inbox for a sign-in link.</p> : (
        <form onSubmit={send} style={{ display: 'grid', gap: 10, maxWidth: 360 }}>
          <label>Email you applied with<input required type="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
          {error && <p role="alert">{error}</p>}
          <button type="submit">Email me a sign-in link</button>
        </form>
      )}
      <p>Not a partner yet? <Link href="/partners/apply">Apply to sell ErpJoy</Link></p>
    </>
  );
}

function Dashboard() {
  const [d, setD] = useState<Portal | null>(null);
  const [error, setError] = useState('');
  const [work, setWork] = useState<Work | null>(null);
  const [team, setTeam] = useState<(TeamData & { kind?: Kind }) | null>(null);
  const [invites, setInvites] = useState<Invite[]>([]);
  const [losing, setLosing] = useState<Portal['deals'][number] | null>(null);
  const [deal, setDeal] = useState({ customer: '', country: '', value: '' });

  const load = useCallback(async () => {
    const { data, error: err } = await db().rpc('portal_overview');
    if (err) {
      const { data: asked } = await db().rpc('portal_invites');
      setInvites((asked as Invite[]) || []);
      setError(err.message);
    } else {
      const portal = data as Portal;
      const { data: ref, error: refErr } = await db().rpc('portal_referral');
      if (!refErr) portal.referral = ref as any;
      // From migration 9510; the page works without it
      const { data: more, error: moreErr } = await db().rpc('portal_work');
      if (!moreErr) setWork(more as Work);
      // From migration 9540; the page works without it
      const { data: people, error: peopleErr } = await db().rpc('portal_team');
      if (!peopleErr) setTeam(people as TeamData & { kind?: Kind });
      setD(portal);
      setError('');
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const act = async (fn: string, args: Record<string, unknown> = {}) => {
    setError('');
    const { error: err } = await db().rpc(fn, args);
    if (err) { setError(err.message); return false; }
    await load();
    return true;
  };
  const signOut = () => getSupabase().auth.signOut();

  const join = async (id: string) => { const { error: err } = await db().rpc('portal_join', { p_invite: id }); if (err) setError(err.message); else { setInvites([]); setError(''); await load(); } };
  if (!d && invites.length > 0) return <><Invites invites={invites} onJoin={join} error={/not a distributor/i.test(error) ? '' : error} /><button onClick={signOut}>Sign out</button></>;
  if (error && !d) return <><p role="alert">{error}</p><p>If you applied, your account opens once we approve you.</p><button onClick={signOut}>Sign out</button></>;
  if (!d) return <p>Loading…</p>;
  const nt = d.me.next_tier;
  const canWork = !work || work.start.agreed;

  return (
    <>
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <h1>{d.me.company_name}</h1><button onClick={signOut}>Sign out</button>
      </div>
      {error && <p role="alert">{error}</p>}
      <p><b>{d.me.tier}</b> · {d.me.commission_pct}% first year, {d.me.recurring_pct}% after · Countries: {d.me.countries.join(', ') || 'none yet'}</p>
      <p>Last 12 months: {money(d.me.won_12m)} paid by {d.me.customers_12m} customers.
        {nt && !d.me.tier_locked && <> Next: <b>{nt.name}</b> at {money(nt.min_annual_revenue)} and {nt.min_active_customers} customers.</>}</p>
      <p>Your commission: {total(d.money || [], (r) => r.held)} held · {total(d.money || [], (r) => r.ready + r.in_payout)} ready or in a payout · {total(d.money || [], (r) => r.paid)} paid</p>

      {work && <StartChecklist work={work} act={act} />}

      {canWork && d.referral && <ShareLink code={d.referral.code} kind={team?.kind || 'other'} signups={d.referral.signups} paying={d.referral.paying} />}

      {canWork && <>
      <h2>Leads for you</h2>
      {work && <p style={{ fontSize: 13, color: '#666' }}>Accept a lead within {work.lead_days} days, or it goes to another partner. You see who to contact after you accept.{work.leads_ok === false ? ' We start sending you leads after your first own customer pays. Share your link above to find one.' : !work.start.trained && ' Read the training above first: leads start after it.'}</p>}
      {d.leads.length === 0 ? <p>No new leads right now.</p> : (
        <table><thead><tr><th>Company</th><th>Country</th><th>Trade</th><th>Est. value</th><th /></tr></thead><tbody>
          {d.leads.map((l) => (
            <tr key={l.id}><td>{l.company_name}</td><td>{l.country}</td><td>{l.trade || '—'}</td><td>{money(l.est_value)}</td>
              <td>{l.status === 'routed' ? <>
                {work?.leads[l.id] && <><small>{timeLeft(work.leads[l.id])}</small><br /></>}
                <button onClick={() => act('portal_lead', { p_lead: l.id, p_action: 'accept' })}>Accept</button>{' '}
                <button onClick={() => act('portal_lead', { p_lead: l.id, p_action: 'return' })}>Pass</button></> : 'Accepted'}</td></tr>
          ))}</tbody></table>
      )}

      <h2>Your deals</h2>
      <form onSubmit={(e) => { e.preventDefault(); act('portal_register_deal', { p_customer: deal.customer, p_country: deal.country, p_annual_value: Number(deal.value) || 0 }).then((ok) => ok && setDeal({ customer: '', country: '', value: '' })); }}
        style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginBottom: 12 }}>
        <input required placeholder="Customer name" value={deal.customer} onChange={(e) => setDeal({ ...deal, customer: e.target.value })} />
        <input required placeholder="Country (AE)" maxLength={2} size={6} value={deal.country} onChange={(e) => setDeal({ ...deal, country: e.target.value.toUpperCase() })} />
        <input type="number" min={0} placeholder="Yearly value $" value={deal.value} onChange={(e) => setDeal({ ...deal, value: e.target.value })} />
        <button type="submit">Register deal</button>
      </form>
      <p style={{ fontSize: 13, color: '#666' }}>Registering protects the customer for you for 90 days. The deal is marked won when the customer pays.</p>
      {d.deals.length === 0 ? <p>No deals yet.</p> : (
        <div style={{ overflowX: 'auto' }}><table><thead><tr><th>Customer</th><th>Country</th><th>Yearly value</th><th>Stage</th>{work && <th>Next step</th>}</tr></thead><tbody>
          {(work ? byNextStep(d.deals, work.deals) : d.deals).map((x) => (
            <tr key={x.id}><td>{x.customer_name}<DealContact deal={x} work={work?.deals[x.id]} act={act} /></td><td>{x.country}</td><td>{money(x.annual_value, x.currency)}</td>
              <td>{x.stage === 'won' ? 'Won' : (
                <select aria-label="Stage" value={x.stage} onChange={(e) => (e.target.value === 'lost' && work ? (setError(''), setLosing(x)) : act('portal_deal_stage', { p_deal: x.id, p_stage: e.target.value }))}>
                  {STAGES.map((s) => <option key={s} value={s}>{STAGE_NAMES[s]}</option>)}</select>)}</td>
              {work && <td><DealNextStep deal={x} work={work.deals[x.id]} act={act} error={error} /></td>}</tr>
          ))}</tbody></table></div>
      )}
      </>}
      {losing && <LostDeal deal={losing} act={act} error={error} onClose={() => setLosing(null)} />}

      <h2>Your commission</h2>
      <p style={{ fontSize: 13, color: '#666' }}>You earn on each payment a customer makes. It is held for 30 days in case they are refunded. A refund after you were paid comes off your next payout.{team && team.min_payout > 0 && ` We pay out from ${money(team.min_payout)}. Less than that is added to the next payout.`}</p>
      {!d.payments?.length ? <p>No commission yet. It starts with a customer’s first payment.</p> : (
        <table><thead><tr><th>Customer</th><th>Paid on</th><th>Rate</th><th>You earn</th><th>Status</th></tr></thead><tbody>
          {d.payments.map((p) => (
            <tr key={p.id}><td>{p.customer}{p.note && <><br /><small className="muted">{p.note}</small></>}</td><td>{day(p.paid_on)}</td><td>{p.rate_pct}%</td><td>{money(p.amount, p.currency)}</td><td>{lineStatus(p)}</td></tr>
          ))}</tbody></table>
      )}

      {canWork && team && <Team team={team} act={act} />}

      <h2>Payouts</h2>
      {d.payouts.length === 0 ? <p>No payouts yet.</p> : (
        <ul>{d.payouts.map((p, i) => <li key={i}>{money(p.amount, p.currency)} · {payoutStatus(p.status)} · {new Date(p.created_at).toLocaleDateString()}</li>)}</ul>
      )}
    </>
  );
}
