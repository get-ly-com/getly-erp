// Start: five screens, about 90 seconds. What you do, what hurts, your team, your ErpJoy, then start.
// Customers never see the word "module": they pick problems, see their own ErpJoy build up on the right.
// The last screen's primary path is "Start free now" — no card, no sales call, no quote to wait for;
// new companies land on the free plan automatically: CRM free for good, 2 modules of their choice free for
// 15 days, any other module by asking (migration 8780). A secondary "request a custom
// quote" path stays for anyone who wants more than the free plan (core.request_price puts the brief
// into the sales desk's CRM). The full 12-step Setup Assistant stays at /onboarding for groups with
// several companies or countries.
import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useMemo, useRef, useState } from 'react';
import ContactFields from '@/components/ContactFields';
import BusinessFinder, { type IndustryHit } from '@/components/BusinessFinder';
import Icon from '@/components/Icon';
import { api, openCompany, rememberCompany } from '@/lib/api';
import { creditPartner, partnerCode } from '@/lib/partnerClaim';
import { fullSetupPath } from '@/lib/partnerRef';
import { createCompany } from '@/lib/createCompany';
import { setFocusModules } from '@/lib/companyProfile';
import { rpc } from '@/lib/db';
import { BASICS } from '@/lib/installedModules';
import { MODULES } from '@/lib/modules';
import { FREE_MODULE, TRIAL_CHOICES, TRIAL_DAYS, TRIAL_PICKS, byChannel, canReach, requestModules, startTrial, type Contact } from '@/lib/moduleTrial';
import { NAV_ADMIN, NAV_FOOT, NAV_GROUPS, type NavProduct } from '@/lib/nav';
import { BEST_TIMES, LOCATIONS, MAX_PAINS, SIZES, TOOLS, briefNote, painsFor, type Brief } from '@/lib/startFlow';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/onboarding.module.css';

// Came from the free audit page on erpjoy.com (?audit=1): remembered for this tab, so it survives the steps
const auditFirst = () => {
  if (typeof window === 'undefined') return false;
  if (new URLSearchParams(window.location.search).get('audit') === '1') sessionStorage.setItem('ej-audit', '1');
  return sessionStorage.getItem('ej-audit') === '1';
};

const STEPS = ['Your business', 'What to fix', 'Your team', 'Your ErpJoy', 'Start'] as const;
const PRODUCTS = new Map<string, NavProduct>(
  [...NAV_GROUPS.flatMap((g) => g.items), ...NAV_ADMIN, ...NAV_FOOT].filter((p) => !p.alias).map((p) => [p.key, p])
);
const nameOf = (key: string) => PRODUCTS.get(key)?.name || key;
const doesOf = (key: string) => MODULES.find((m) => m.key === key)?.does || '';

type Country = { country: string; name: string };
type Invite = { id: string; company: string; role: string };
type Task = { text: string; state: 'wait' | 'ok' | 'bad'; why?: string };
// What each setup step is called on screen, keyed as core.start_setup reports them
const SETUP_STEPS: Record<string, string> = { country: 'Local tax, accounts and holidays', trade: 'Your trade\'s templates', profile: 'What you want to fix first' };

export default function Start() {
  const router = useRouter();
  const [ready, setReady] = useState(false);
  const [step, setStep] = useState(0);
  const [opened] = useState(() => Date.now());
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [invites, setInvites] = useState<Invite[]>([]);
  const [countries, setCountries] = useState<Country[]>([]);

  const [trade, setTrade] = useState<IndustryHit | null>(null);
  const [country, setCountry] = useState('');
  const [suggested, setSuggested] = useState<string[]>([]);
  const [pains, setPains] = useState<string[]>([]);
  const [size, setSize] = useState('');
  const [locations, setLocations] = useState('');
  const [tools, setTools] = useState<string[]>([]);
  const [picked, setPicked] = useState<string[] | null>(null);
  const [wanted, setWanted] = useState<string[]>([]);
  const [reach, setReach] = useState<Contact>({ channel: 'whatsapp', phone: '' });
  const [showAll, setShowAll] = useState(false);
  const [blocked, setBlocked] = useState('');

  const [company, setCompany] = useState('');
  const [contact, setContact] = useState('');
  const [email, setEmail] = useState('');
  const [phone, setPhone] = useState('');
  const [bestTime, setBestTime] = useState<string>(BEST_TIMES[0]);
  const [partnerHelp, setPartnerHelp] = useState(true);
  const [shareContact, setShareContact] = useState(false);
  const [canShare, setCanShare] = useState(false);
  const [tenantId, setTenantId] = useState('');
  const finished = useRef(new Set<string>());
  const [tasks, setTasks] = useState<Task[]>([]);
  const [setupIssues, setSetupIssues] = useState<string[]>([]);
  const [sent, setSent] = useState(false);
  const [wantQuote, setWantQuote] = useState(false);

  const track = (event: string, data: Record<string, unknown> = {}) => {
    getSupabase().rpc('log_onboarding_event', { p_event: event, p_step: STEPS[step] || 'done', p_tenant: tenantId || null,
      p_data: { flow: 'start', ...data, seconds: Math.round((Date.now() - opened) / 1000) } }).then(() => undefined, () => undefined);
  };

  // Signed-in people without a company start here; someone who already has one goes to their workspace
  // unless they chose "Add a company" (?new=1)
  useEffect(() => {
    getSupabase().auth.getSession().then(async ({ data }) => {
      if (!data.session) return router.replace('/login');
      setEmail(data.session.user.email || '');
      const adding = new URLSearchParams(window.location.search).get('new') === '1';
      if (!adding) {
        const me = await api.get('/api/me').catch(() => null);
        if (me?.tenant?.id) return router.replace(auditFirst() ? '/dashboard/brain/audit' : '/dashboard/today');
      }
      // One free company per person and one company per company email: say so before the form, not after it
      getSupabase().rpc('signup_check').then(({ data: check }) => { if (check && !check.ok) setBlocked(check.message); }, () => undefined);
      api.get('/api/invites').then((list) => setInvites(Array.isArray(list) ? list : [])).catch(() => setInvites([]));
      setReady(true);
    });
    // Migration 9510 may not be there yet. Asked about no company at all, it refuses; when missing, it is not found.
    getSupabase().schema('distribution').rpc('partner_sharing', { p_tenant: '00000000-0000-0000-0000-000000000000' })
      .then(({ error: e }) => setCanShare(e?.code === '42501'), () => undefined);
    getSupabase().schema('accounting').from('country_packs').select('country, name').order('name')
      .then(({ data }) => setCountries((data as Country[]) || []), () => setCountries([]));
  }, []);
  useEffect(() => { if (ready) track('step_view'); }, [step, ready]);
  useEffect(() => setError(''), [step]);

  // The trade decides the starting modules (core.trade_modules, migration 4500)
  useEffect(() => {
    if (!trade) return;
    let live = true;
    rpc<{ modules: string[] }>('core', 'trade_modules', { p_trade: trade.code }, false)
      .then((r) => { if (live) setSuggested((r?.modules || []).filter((k) => PRODUCTS.has(k) && !BASICS.has(k))); })
      .catch(() => { if (live) setSuggested([]); });
    return () => { live = false; };
  }, [trade?.code]);

  const painList = useMemo(() => painsFor(trade?.pack), [trade?.pack]);
  const chosen = painList.filter((p) => pains.includes(p.key));
  // CRM is free for good. The trade and the chosen problems put the modules that help most first; the first
  // two are ticked to start with, and the company can choose any others instead.
  const suggestedKeys = useMemo(() => {
    const keys = [...chosen.flatMap((p) => p.modules), ...suggested];
    return Array.from(new Set(keys)).filter((k) => TRIAL_CHOICES.some((p) => p.key === k));
  }, [suggested, pains, painList]);
  const trialKeys = picked ?? suggestedKeys.slice(0, TRIAL_PICKS);
  const picksFull = trialKeys.length >= TRIAL_PICKS;
  const choices = [...suggestedKeys, ...TRIAL_CHOICES.map((p) => p.key).filter((k) => !suggestedKeys.includes(k))];
  const shown = showAll ? choices : choices.filter((k, i) => i < Math.max(suggestedKeys.length, 4) || trialKeys.includes(k) || wanted.includes(k));
  const kept = [FREE_MODULE, ...trialKeys];
  const promiseOf = (key: string) => chosen.find((p) => p.modules.includes(key))?.plan[0] || doesOf(key);
  const fixes = (key: string) => chosen.filter((p) => p.modules.includes(key)).map((p) => p.label);

  const togglePain = (key: string) => {
    setPains((list) => (list.includes(key) ? list.filter((k) => k !== key) : list.length >= MAX_PAINS ? list : [...list, key]));
    setPicked(null);
    setWanted([]);
  };
  const toggleTool = (tool: string) => setTools((list) => (list.includes(tool) ? list.filter((t) => t !== tool) : [...list, tool]));
  const togglePick = (key: string) => {
    setPicked(trialKeys.includes(key) ? trialKeys.filter((k) => k !== key) : picksFull ? trialKeys : [...trialKeys, key]);
    setWanted((list) => list.filter((k) => k !== key));
  };
  const toggleWanted = (key: string) => setWanted((list) => (list.includes(key) ? list.filter((k) => k !== key) : [...list, key]));

  const say = (text: string) => setTasks((t) => [...t, { text, state: 'wait' }]);
  const settle = (state: Task['state']) => setTasks((t) => t.map((x, i) => (i === t.length - 1 ? { ...x, state } : x)));
  const task = async (text: string, fn: () => Promise<unknown>, required = false) => {
    say(text);
    try { await fn(); settle('ok'); } catch (err: any) {
      setTasks((t) => t.map((x, i) => (i === t.length - 1 ? { ...x, state: 'bad', why: err?.message || 'Didn\'t finish' } : x)));
      track('setup_step_failed', { step: text, message: String(err?.message || '').slice(0, 120) });
      if (required) throw err;
    }
  };

  const brief = (): Brief & { note: string } => {
    const b: Brief = {
      company: company.trim(), contact_name: contact.trim(), email: email.trim(), phone: phone.trim(), best_time: bestTime,
      country, country_name: countries.find((c) => c.country === country)?.name || country,
      trade: trade?.code || '', trade_name: trade?.name || '', pack: trade?.pack || null,
      pains, size, locations, tools, modules: kept, switched_off: suggestedKeys.filter((k) => !trialKeys.includes(k)),
      seconds: Math.round((Date.now() - opened) / 1000)
    };
    return { ...b, note: briefNote(b, (k) => painList.find((p) => p.key === k)?.label || k, nameOf) };
  };

  // Creates the tenant (free plan by default) and switches on the chosen modules. Shared by both
  // "Start free" and "Request a custom quote" — the workspace itself needs no quote or approval.
  // After a failure the button runs this again: steps that finished are skipped, so a retry picks up where it stopped.
  const createWorkspace = async (): Promise<string> => {
    let id = tenantId;
    const step = async (key: string, text: string, fn: () => Promise<unknown>, required = false) => {
      if (finished.current.has(key)) return;
      await task(text, fn, required);
      finished.current.add(key);
    };
    if (!id) await task(`Creating ${company.trim()}`, async () => { id = (await createCompany(company)).id; }, true);
    setTenantId(id);
    rememberCompany(id);
    // Must run before start_setup sets the country, which is when a partner lead would be created
    if (!partnerHelp) {
      await step('private', 'Keeping your details private from partners', async () => {
        const { error: e } = await getSupabase().schema('distribution').rpc('set_partner_sharing', { p_tenant: id, p_share: false });
        if (e) throw e;
      }, true);
    }
    // Only when they ticked it: a partner who accepts them then sees their name and sign-in email
    if (partnerHelp && shareContact) {
      await step('contact', 'Sharing your contact details with a local partner', () => rpc('distribution', 'share_contact', { p_tenant: id, p_name: contact.trim() }, false));
    }
    // Claim referral if the user came through a partner link
    const partner = await partnerCode();
    if (partner) await step('partner', 'Crediting partner', () => creditPartner(id, partner));
    // One call: a new owner hasn't set up two-step sign-in yet, and start_setup is the only way in for these steps
    await step('setup', `Setting up ErpJoy for ${trade?.name || company.trim()} in ${countries.find((c) => c.country === country)?.name || 'your country'}`, async () => {
      const { data, error: e } = await getSupabase().schema('core').rpc('start_setup', {
        p_tenant: id, p_country: country || null, p_trade: trade?.code || null,
        p_profile: {
          website: '', competitors: [], edge: {}, sources: [], modules: kept, team_size: size,
          profile: { name: company.trim(), industry_type: trade?.code || null, priority: pains[0] || null, pains, locations, tools,
            plan_30_60_90: chosen[0]?.plan || null }
        }
      });
      if (e) throw e;
      const failed = Object.entries((data || {}) as Record<string, string>).filter(([, result]) => result !== 'ok');
      if (failed.length) {
        setSetupIssues(failed.map(([key]) => SETUP_STEPS[key] || key));
        throw new Error(failed.map(([key, why]) => `${SETUP_STEPS[key] || key}: ${why}`).join('; '));
      }
    });
    // These three are required: a lost trial or request must not pass silently
    await step('free', `Switching on ${nameOf(FREE_MODULE)}, free for good`, async () => {
      const { error: e } = await getSupabase().schema('core').rpc('set_modules', { p_tenant: id, p_on: [...BASICS, FREE_MODULE] });
      if (e) throw e;
    }, true);
    if (trialKeys.length) await step('trial', `Starting your ${TRIAL_DAYS}-day free trial of ${trialKeys.map(nameOf).join(' and ')}`, () => startTrial(id, trialKeys), true);
    if (wanted.length) await step('ask', `Asking for a trial of ${wanted.map(nameOf).join(', ')}`, () => requestModules(id, wanted, reach, contact), true);
    setFocusModules(id, kept);
    return id;
  };

  // Free plan, no sales step: create the workspace and go straight to the dashboard.
  const startFree = async () => {
    setBusy(true);
    setError('');
    setTasks([]);
    try {
      const id = await createWorkspace();
      track('started_free', { pains, size, modules: kept.length });
      rememberCompany(id);
      window.location.assign(auditFirst() ? '/dashboard/import?audit=1' : '/dashboard/today');
    } catch (err: any) {
      setError(err?.message || 'Something went wrong. Please try again.');
      track('start_failed', { message: String(err?.message || '').slice(0, 120) });
      setBusy(false);
    }
  };

  // Only for people who want more than the free plan and would rather talk to a specialist first.
  const requestQuote = async () => {
    setBusy(true);
    setError('');
    setTasks([]);
    try {
      const id = await createWorkspace();
      await task('Sending your details to a specialist', async () => {
        const { error: e } = await getSupabase().schema('core').rpc('request_price', { p_tenant: id, p_brief: brief() });
        if (e) throw e;
      }, true);
      setSent(true);
      track('price_requested', { pains, size, modules: kept.length });
    } catch (err: any) {
      setError(err?.message || 'Something went wrong. Please try again.');
      track('start_failed', { message: String(err?.message || '').slice(0, 120) });
    }
    setBusy(false);
  };

  if (!ready) return <div className={s.boot} aria-busy="true" aria-label="Starting ErpJoy"><div className={s.logo}>E</div><div className={s.bootBar}><div className={s.bootFill} /></div></div>;

  const reachable = Boolean(phone.trim() || email.trim());
  const askOk = !wanted.length || canReach(reach);
  const canNext = [Boolean(trade && country) && !blocked, pains.length > 0, Boolean(size && locations), askOk, false][step];
  const canStartFree = Boolean(company.trim() && contact.trim()) && askOk && !busy;
  const canRequestQuote = Boolean(company.trim() && contact.trim() && reachable) && askOk && !busy;

  return (
    <div className={s.desk}>
      <main className={s.window} aria-labelledby="start-title">
        <div className={s.titlebar}>
          <span className={`${s.light} ${s.red}`} /><span className={`${s.light} ${s.yellow}`} /><span className={`${s.light} ${s.green}`} />
          <div className={s.wtitle} id="start-title">ErpJoy — {sent ? 'Done' : STEPS[step]}</div>
        </div>

        <div className={s.body}>
          <section className={s.pane} key={sent ? 'sent' : step} aria-live="polite">
            {sent ? (
              <>
                <div className={s.glyph}><Icon name="paid" size={28} /></div>
                <h1 className={s.h}>Your price is on its way</h1>
                <p className={s.sub}>A specialist will contact you {phone.trim() ? 'on WhatsApp' : 'by email'} within one business day, in the {bestTime.toLowerCase()}, with a price for {company.trim()}. Your ErpJoy is ready now, so you can look around while you wait.</p>
                <p className={s.card} style={{ marginTop: 12 }}>
                  <strong>{auditFirst() ? 'Next: your free AI staff audit.' : 'While you wait: see what your AI staff would do.'}</strong> Bring in your customers, invoices and bills, and your AI staff check them once and show you the jobs, the money involved and the hours saved.{' '}
                  {auditFirst()
                    ? <Link className="button primary" href="/dashboard/import?audit=1">Bring in your data</Link>
                    : <><Link href="/dashboard/import">Bring in your data</Link> · <Link href="/dashboard/brain/audit">AI staff audit</Link></>}
                </p>
                {setupIssues.length > 0 && (
                  <p className={s.card} role="alert" style={{ marginTop: 12 }}>
                    Some of your setup didn't finish: {setupIssues.join(', ')}. Our specialist will see this, or you can finish it on <Link href="/dashboard/setup/company">Setup › Company</Link>.
                  </p>
                )}
              </>
            ) : step === 0 ? (
              <>
                {invites.map((invite) => (
                  <div className={s.card} key={invite.id} style={{ marginBottom: 12 }}>
                    You've been invited to <strong>{invite.company}</strong> as {invite.role}.{' '}
                    <button type="button" className="primary" disabled={busy} onClick={async () => openCompany(await api.post(`/api/invites/${invite.id}/accept`, {}))}>Join {invite.company}</button>
                  </div>
                ))}
                {blocked && (
                  <div className={s.card} role="alert" style={{ marginBottom: 12 }}>
                    <strong>You can&apos;t start another free company.</strong> {blocked}
                  </div>
                )}
                <h1 className={s.h}>What does your business do?</h1>
                <p className={s.sub}>Type it in your own words. We set ErpJoy up for exactly that business.</p>
                <BusinessFinder value={trade?.code} autoFocus onPick={(h) => { setTrade(h); setPains([]); setPicked(null); setWanted([]); track('trade_picked', { code: h.code }); }} />
                {trade && <p className={s.sub} style={{ marginTop: 8 }}>Selected: <strong>{trade.name}</strong></p>}
                <label className={s.field} style={{ marginTop: 12 }}>Where is it based?
                  <select value={country} onChange={(e) => setCountry(e.target.value)}>
                    <option value="">Choose a country</option>
                    {countries.map((c) => <option key={c.country} value={c.country}>{c.name}</option>)}
                  </select>
                </label>
              </>
            ) : step === 1 ? (
              <>
                <h1 className={s.h}>What's slowing you down most?</h1>
                <p className={s.sub}>Pick up to {MAX_PAINS}. We set ErpJoy up to fix these first.</p>
                <div className={s.grid} role="group" aria-label="What to fix first">
                  {painList.map((p) => (
                    <button key={p.key} type="button" aria-pressed={pains.includes(p.key)} className={`${s.tile} ${pains.includes(p.key) ? s.tileOn : ''}`}
                      disabled={!pains.includes(p.key) && pains.length >= MAX_PAINS} onClick={() => togglePain(p.key)}>
                      <strong>{p.label}</strong><small>{p.line}</small>
                    </button>
                  ))}
                </div>
              </>
            ) : step === 2 ? (
              <>
                <h1 className={s.h}>Tell us about your team</h1>
                <p className={s.sub}>Three taps. It helps us suggest the right setup and price.</p>
                <div className={s.qs}>
                  <Choice legend="How many people work there?" options={SIZES} value={[size]} onPick={setSize} />
                  <Choice legend="How many locations or sites?" options={LOCATIONS} value={[locations]} onPick={setLocations} />
                  <Choice legend="What do you use today? (pick any)" options={TOOLS} value={tools} onPick={toggleTool} />
                </div>
              </>
            ) : step === 3 ? (
              <>
                <h1 className={s.h}>Here's your ErpJoy</h1>
                <p className={s.sub}>CRM is free for good. Choose {TRIAL_PICKS} more modules to use free for {TRIAL_DAYS} days. Want others too? Ask, and we&apos;ll contact you to set up a trial.</p>
                <div className={`${s.row} ${s.rowOn}`} style={{ alignItems: 'flex-start', gap: 10 }}>
                  <Icon name={PRODUCTS.get(FREE_MODULE)?.icon || 'crm'} size={18} />
                  <span style={{ display: 'grid', gap: 2, flex: 1 }}><strong>{nameOf(FREE_MODULE)}</strong><small className="muted">{promiseOf(FREE_MODULE)}</small></span>
                  <span className="badge" style={{ whiteSpace: 'nowrap' }}>Free for good</span>
                </div>
                <p style={{ margin: '14px 0 8px', fontWeight: 600 }} role="status">{trialKeys.length} of {TRIAL_PICKS} chosen to try</p>
                <div className={s.list} style={{ maxHeight: 'none' }} role="group" aria-label={`Choose ${TRIAL_PICKS} modules to try`}>
                  {shown.map((key) => {
                    const trying = trialKeys.includes(key);
                    const asked = wanted.includes(key);
                    return (
                      <div key={key} className={`${s.row} ${trying ? s.rowOn : ''}`} style={{ alignItems: 'flex-start', gap: 10 }}>
                        <label style={{ display: 'flex', flexDirection: 'row', gap: 10, alignItems: 'flex-start', flex: 1, minWidth: 0 }}>
                          {trying || !picksFull
                            ? <input type="checkbox" style={{ width: 'auto', marginTop: 3 }} checked={trying} onChange={() => togglePick(key)} />
                            : <Icon name="lock" size={16} />}
                          <span style={{ display: 'grid', gap: 2 }}>
                            <strong>{nameOf(key)}</strong>
                            <small className="muted">{promiseOf(key)}</small>
                            {fixes(key).length > 0 && <small>Fixes: {fixes(key).join(', ')}</small>}
                          </span>
                        </label>
                        {trying ? <span className="badge" style={{ whiteSpace: 'nowrap' }}>Free {TRIAL_DAYS} days</span>
                          : (picksFull || asked) && <button type="button" className={`small ${asked ? 'primary' : ''}`} aria-pressed={asked} aria-label={`Ask for a trial of ${nameOf(key)}`} style={{ whiteSpace: 'nowrap' }} onClick={() => toggleWanted(key)}>{asked ? 'Asked' : 'Ask for a trial'}</button>}
                      </div>
                    );
                  })}
                </div>
                {!showAll && shown.length < choices.length && (
                  <button type="button" className={`ghost ${s.linkish}`} style={{ marginTop: 10 }} onClick={() => setShowAll(true)}>Show all {choices.length} modules</button>
                )}
                {wanted.length > 0 && (
                  <div className={s.card} style={{ marginTop: 12 }}>
                    <p style={{ margin: '0 0 8px' }}>We&apos;ll contact you about a trial of <strong>{wanted.map(nameOf).join(', ')}</strong>.</p>
                    <ContactFields value={reach} onChange={setReach} />
                  </div>
                )}
                <p className="muted" style={{ fontSize: 13, marginTop: 10 }}>Today, Team chat, Documents, Templates, Import and Security are always included.</p>
              </>
            ) : (
              <>
                <h1 className={s.h}>Start free — no card, no sales call</h1>
                <p className={s.sub}>Your ErpJoy is ready the moment you press the button. Free covers 1 person, your trade, 1 country and CRM for good{trialKeys.length ? `, plus ${trialKeys.map(nameOf).join(' and ')} for ${TRIAL_DAYS} days` : ''}. After that they lock until you upgrade, and nothing you entered is lost.{wanted.length ? ` We'll contact you ${byChannel(reach.channel)} about ${wanted.map(nameOf).join(', ')}.` : ''}</p>
                <label className={s.field}>Company name<input required value={company} maxLength={200} onChange={(e) => setCompany(e.target.value)} placeholder="Al Noor Cleaning LLC" disabled={Boolean(tenantId)} /></label>
                <label className={s.field}>Your name<input required value={contact} maxLength={120} onChange={(e) => setContact(e.target.value)} autoComplete="name" /></label>
                <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start', marginTop: 10, fontSize: 13 }}>
                  <input type="checkbox" style={{ width: 'auto', marginTop: 2 }} checked={partnerHelp} disabled={Boolean(tenantId)} onChange={(e) => setPartnerHelp(e.target.checked)} />
                  <span>A local ErpJoy partner may contact us to help with set-up. We share only your company name, country and trade, never your business data.</span>
                </label>
                {partnerHelp && canShare && (
                  <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start', marginTop: 10, fontSize: 13 }}>
                    <input type="checkbox" style={{ width: 'auto', marginTop: 2 }} checked={shareContact} disabled={Boolean(tenantId)} onChange={(e) => setShareContact(e.target.checked)} />
                    <span>Share my name and email too, so the partner can contact me directly. You can stop this any time in Plan &amp; billing.</span>
                  </label>
                )}
                {!wantQuote ? (
                  <button type="button" className={`ghost ${s.linkish}`} style={{ marginTop: 10 }} onClick={() => setWantQuote(true)}>
                    Need more than the free plan? Request a custom quote instead
                  </button>
                ) : (
                  <>
                    <label className={s.field}>WhatsApp number<input value={phone} maxLength={20} inputMode="tel" autoComplete="tel" onChange={(e) => setPhone(e.target.value)} placeholder="+971 50 123 4567" /></label>
                    <label className={s.field}>Work email<input type="email" value={email} maxLength={200} autoComplete="email" onChange={(e) => setEmail(e.target.value)} /></label>
                    <Choice legend="Best time to reach you" options={BEST_TIMES} value={[bestTime]} onPick={setBestTime} />
                    <p className="muted" style={{ fontSize: 13, marginTop: 6 }}>A specialist contacts you with a price for your full setup; nothing is charged without a quote you approve.</p>
                  </>
                )}
                {tasks.length > 0 && (
                  <ul className={s.log} style={{ marginTop: 12 }}>
                    {tasks.map((t, i) => <li key={i} className={t.state === 'ok' ? s.ok : ''}><span aria-hidden>{t.state === 'ok' ? '✓' : t.state === 'bad' ? '!' : '…'}</span><span>{t.text}{t.why && <><br /><small>{t.why}</small></>}</span></li>)}
                  </ul>
                )}
              </>
            )}
            {error && <p className="error" role="alert" style={{ marginTop: 12 }}>{error}</p>}
          </section>

          <aside className={s.preview} aria-label="Your ErpJoy so far">
            <strong style={{ fontSize: 13 }}>Your ErpJoy</strong>
            <dl className={s.card}>
              <dt>Business</dt><dd>{trade?.name || '—'}</dd>
              <dt>Country</dt><dd>{countries.find((c) => c.country === country)?.name || '—'}</dd>
              <dt>Fix first</dt><dd>{chosen.map((p) => p.label).join(', ') || '—'}</dd>
              <dt>Team</dt><dd>{size ? `${size} people · ${locations || '?'} location${locations === '1' ? '' : 's'}` : '—'}</dd>
            </dl>
            <span className="muted" style={{ fontSize: 12 }}>Your menu ({kept.length})</span>
            <ul style={{ listStyle: 'none', margin: 0, padding: 0, display: 'grid', gap: 6 }}>
              {kept.map((key) => <li key={key} style={{ display: 'flex', gap: 8, alignItems: 'center', fontSize: 14 }}><Icon name={PRODUCTS.get(key)?.icon || 'sparkle'} size={16} />{nameOf(key)}<small className="muted" style={{ marginLeft: 'auto' }}>{key === FREE_MODULE ? 'Free' : `${TRIAL_DAYS}-day trial`}</small></li>)}
            </ul>
          </aside>
        </div>

        <div className={s.footer}>
          <div className={s.dots} aria-label={`Step ${step + 1} of ${STEPS.length}`}>
            {STEPS.map((label, i) => <span key={label} className={`${s.dot} ${i === step ? s.dotOn : i < step ? s.dotDone : ''}`} />)}
          </div>
          {step === 0 && <Link href={fullSetupPath(router.query.ref)} className={`ghost ${s.linkish}`}>Several companies or countries? Full setup</Link>}
          {step > 0 && !sent && !tenantId && <button type="button" className="ghost" disabled={busy} onClick={() => setStep(step - 1)}>Back</button>}
          {tenantId && !sent && !busy && <button type="button" className="ghost" onClick={() => { rememberCompany(tenantId); window.location.assign('/dashboard/today'); }}>Open ErpJoy anyway</button>}
          {sent ? (
            <button type="button" className="primary" onClick={() => { rememberCompany(tenantId); window.location.assign('/dashboard/today'); }}>Open my ErpJoy</button>
          ) : step === STEPS.length - 1 ? (
            wantQuote ? (
              <button type="button" className="primary" disabled={!canRequestQuote} onClick={requestQuote}>{busy ? 'Setting up…' : tenantId ? 'Try again' : 'Create my ErpJoy and request a quote'}</button>
            ) : (
              <button type="button" className="primary" disabled={!canStartFree} onClick={startFree}>{busy ? 'Setting up…' : tenantId ? 'Try again' : 'Start free now'}</button>
            )
          ) : (
            <button type="button" className="primary" disabled={!canNext} onClick={() => setStep(step + 1)}>Continue</button>
          )}
        </div>
      </main>
    </div>
  );
}

function Choice({ legend, options, value, onPick }: { legend: string; options: readonly string[]; value: string[]; onPick: (v: string) => void }) {
  return (
    <fieldset className={s.q}>
      <legend>{legend}</legend>
      <div className={s.qOpts}>
        {options.map((o) => (
          <button key={o} type="button" aria-pressed={value.includes(o)} className={`${s.qOpt} ${value.includes(o) ? s.qOn : ''}`} onClick={() => onPick(o)}>{o}</button>
        ))}
      </div>
    </fieldset>
  );
}
