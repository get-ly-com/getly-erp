// Setup Assistant: the first run after signup. One window, one question at a time,
// like a Mac's first boot. It creates the company, installs the country and
// industry packs, picks the modules to start with, invites the team and then
// hands over to the Brain on Today.
import BusinessFinder, { type IndustryHit } from '@/components/BusinessFinder';
import TradeUpsellModal from '@/components/TradeUpsellModal';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import { api, openCompany, rememberCompany } from '@/lib/api';
import { rpc } from '@/lib/db';
import { parseAmount } from '@/lib/parseAmount';
import { NAV_GROUPS, type NavProduct } from '@/lib/nav';
import { EMPTY_DNA, QUESTIONS, TIER_LABEL, applyAnswer, recommend, type Dna, type Tier } from '@/lib/modules';
import type { Overview } from '@/lib/packs';
import { setPrefill } from '@/lib/prefill';
import { setFocusModules } from '@/lib/companyProfile';
import { switchModule } from '@/lib/moduleSwitch';
import { getSupabase } from '@/lib/supabase';
import { GENERAL_PAINS } from '@/lib/startFlow';
import s from '@/styles/onboarding.module.css';

// Twelve screens grouped into seven phases. Each phase takes the method one top firm is known for.
const STEPS = ['Welcome', 'Research', 'Company', 'Priority', 'Industry', 'Modules', 'Team', 'Compliance', 'Cash', 'Install', 'First win', 'Mission Control'] as const;
const PHASES: { name: string; from: string; screens: number[] }[] = [
  { name: 'Brief', from: 'Military briefing', screens: [0, 1, 2] },
  { name: 'Diagnose', from: 'McKinsey', screens: [3] },
  { name: 'Blueprint', from: 'Deloitte', screens: [4, 5, 6] },
  { name: 'Compliance', from: 'KPMG', screens: [7] },
  { name: 'Cash', from: 'JP Morgan', screens: [8, 9] },
  { name: 'First win', from: 'BCG', screens: [10] },
  { name: 'Mission Control', from: 'Bain', screens: [11] }
];
// The one problem to fix first. It adds the modules that fix it and shapes the 30/60/90 plan.
const PAINS = GENERAL_PAINS;
// What the country pack switches on, shown as a checklist on the Compliance screen
const CONTROLS = ['VAT / GST / sales tax rates and returns', 'Local chart of accounts', 'Payroll rules and public holidays', 'Audit trail on every change', 'Approvals and segregation of duties', 'E-invoicing where the law requires it'];
// What the AI can set up during install. Each one is listed afterwards and can be undone.
type Auto = 'currency' | 'items' | 'competitors' | 'discovery' | 'brain';
type Depth = 'quick' | 'smart' | 'enterprise';
const DEPTHS: [Depth, string, string][] = [
  ['quick', 'Quick Start', 'Your website, one plan to approve, done in about 3 minutes'],
  ['smart', 'Smart Setup', 'Walk through country, industry, modules and team one by one'],
  ['enterprise', 'Enterprise', 'Several companies, countries or branches. We set it up with you']
];
const HELLOS = ['Hello', 'Bonjour', 'Hola', 'مرحبا', 'Hallo', 'Ciao', 'こんにちは', 'Olá', 'नमस्ते', 'Merhaba'];

const PICKABLE: NavProduct[] = NAV_GROUPS.slice(1).flatMap((g) => g.items).filter((p) => !p.alias && p.status !== 'coming');
const ALWAYS = ['accounting', 'crm', 'hr'];

// Modules a new company in each industry usually starts with
const SUGGEST: [RegExp, string[]][] = [
  [/retail|shop|commerce|wholesale|trade/i, ['inventory', 'shop', 'pos', 'revenue']],
  [/restaurant|food|hospitality|cafe/i, ['inventory', 'pos', 'scheduler']],
  [/manufactur|factory|industrial/i, ['inventory', 'manufacturing', 'iot', 'projects']],
  [/construct|property|real estate/i, ['projects', 'field', 'docs']],
  [/clinic|health|medical/i, ['scheduler', 'docs', 'subscriptions']],
  [/service|agency|consult|professional/i, ['projects', 'subscriptions', 'docs']],
  [/software|saas|tech/i, ['subscriptions', 'revenue', 'projects']],
  [/logistic|transport|field/i, ['field', 'iot', 'inventory']]
];

type Competitor = { name: string; domain: string; why: string; strength: string; weakness: string };
type Research = {
  website: string; searches: number;
  profile: { name: string; summary: string; industry: string; country: string; city: string; offerings: string[]; customers: string; business_model: string; size_hint: string; currency: string; channels: string[]; dna?: Dna };
  competitors: Competitor[];
  edge: { position: string; gaps: string[]; moves: string[]; erp_focus: string[] };
  sources: { title: string; url: string }[];
};
const PROFILE_KEY = 'getly.company-profile';
const SCAN = ['Reading your homepage', 'Working out what you sell and to whom', 'Searching for your competitors', 'Comparing products, prices and reach', 'Finding where you can win'];
// ERP areas the research names, mapped to module keys
const FOCUS: [RegExp, string][] = [[/inventor|stock|warehouse/i, 'inventory'], [/subscri|recurring/i, 'subscriptions'], [/field|dispatch/i, 'field'],
  [/manufactur|production/i, 'manufacturing'], [/project|timesheet/i, 'projects'], [/shop|e-?commerce|online store/i, 'shop'], [/point of sale|\bpos\b/i, 'pos'],
  [/schedul|booking|appointment/i, 'scheduler'], [/marketing|campaign/i, 'marketing'], [/payroll|\bhr\b|people/i, 'hr'], [/hiring|recruit|contractor/i, 'workforce'],
  [/document|contract/i, 'docs'], [/forecast|analytic|report/i, 'analytics'], [/revenue|billing/i, 'revenue'], [/spend|expense|procure/i, 'spend']];

type Invite = { email: string; role: string };
type LogLine = { text: string; state: 'wait' | 'ok' | 'bad' };

export default function Onboarding() {
  const router = useRouter();
  const [step, setStep] = useState(0);
  // Busy screens are split into smaller screens inside one step
  const [sub, setSub] = useState(0);
  const [hello, setHello] = useState(0);
  const [ready, setReady] = useState(false);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);

  const [invites, setInvites] = useState<any[]>([]);
  const [tenantId, setTenantId] = useState('');
  const [name, setName] = useState('');
  const [size, setSize] = useState('2-10');

  const [overview, setOverview] = useState<Overview | null>(null);
  const [search, setSearch] = useState('');
  const [country, setCountry] = useState('');
  const [taxNumber, setTaxNumber] = useState('');
  const [industry, setIndustry] = useState('');
  const [template, setTemplate] = useState<{ code: string; name: string } | null>(null);
  const [modules, setModules] = useState<string[]>(ALWAYS);
  const [team, setTeam] = useState<Invite[]>([{ email: '', role: 'accountant' }]);

  const [website, setWebsite] = useState('');
  const [hints, setHints] = useState('');
  const [named, setNamed] = useState('');
  const [found, setFound] = useState<Research | null>(null);
  const [scanning, setScanning] = useState(false);
  const [scan, setScan] = useState(0);
  const [addComp, setAddComp] = useState('');

  const [log, setLog] = useState<LogLine[]>([]);
  const [done, setDone] = useState(false);
  const [depth, setDepth] = useState<Depth>('quick');
  const [depthPicked, setDepthPicked] = useState(false);
  const [dna, setDna] = useState<Dna>(EMPTY_DNA);
  const [touched, setTouched] = useState(false);
  const [opened] = useState(() => Date.now());
  const track = (event: string, data: Record<string, unknown> = {}) => {
    getSupabase().rpc('log_onboarding_event', { p_event: event, p_step: STEPS[step], p_tenant: tenantId || null, p_data: { ...data, seconds: Math.round((Date.now() - opened) / 1000), depth } })
      .then(() => undefined, () => undefined);
  };
  const [auto, setAuto] = useState<Record<Auto, boolean>>({ currency: true, items: true, competitors: true, discovery: true, brain: true });
  const [made, setMade] = useState<string[]>([]);
  const [started, setStarted] = useState(0);
  const [clock, setClock] = useState(0);
  useEffect(() => { if (!started || done) return; const t = setInterval(() => setClock(Math.round((Date.now() - started) / 1000)), 1000); return () => clearInterval(t); }, [started, done]);
  const [boot, setBoot] = useState(true);
  const [pain, setPain] = useState('');
  const [fast, setFast] = useState(false);
  const [cash, setCash] = useState('');
  const [offered, setOffered] = useState<string[]>([]);
  const [showTradeUpsell, setShowTradeUpsell] = useState(false);
  const [planForUpsell, setPlanForUpsell] = useState<'free' | 'starter' | 'pro'>('free');
  const [tradeUpsellShown, setTradeUpsellShown] = useState(false);
  const painInfo = PAINS.find((p) => p.key === pain);
  // Blueprint: what we know about the business (research, the one-line description) is matched to
  // the 1,339 business types; only the 5 closest are shown, with the best one already picked
  const [matches, setMatches] = useState<IndustryHit[]>([]);
  const [matching, setMatching] = useState(false);
  const [browseAll, setBrowseAll] = useState(false);
  const clues = useMemo(() => {
    const p = found?.profile;
    return Array.from(new Set([p?.industry, hints, ...(p?.offerings || []).slice(0, 3), p?.summary?.split(/[.!?]/)[0]]
      .map((x) => (x || '').trim()).filter((x) => x.length > 2))).slice(0, 5);
  }, [found, hints]);
  useEffect(() => {
    // Quick Start skips the Industry screen, so the match also runs on the Cash plan
    if ((step !== 4 && !(fast && step === 8)) || !clues.length || matches.length) return;
    let live = true;
    setMatching(true);
    Promise.all(clues.map((q) => rpc<IndustryHit[]>('core', 'find_industry', { p_text: q.slice(0, 120) }, false).catch(() => [] as IndustryHit[])))
      .then((lists) => {
        if (!live) return;
        // A type found by several clues ranks higher than one found by a single clue
        const best = new Map<string, IndustryHit & { total: number }>();
        lists.forEach((list, li) => (list || []).filter((h) => h.pack).forEach((h, rank) => {
          const weight = (li === 0 ? 1.5 : 1) * (1 / (rank + 1)) + (h.score || 0);
          const prev = best.get(h.code);
          best.set(h.code, { ...h, total: (prev?.total || 0) + weight });
        }));
        const top = Array.from(best.values()).sort((a, b) => b.total - a.total).slice(0, 5);
        setMatches(top);
        if (top[0] && !template) { setTemplate({ code: top[0].code, name: top[0].name }); if (top[0].pack) pickIndustry(top[0].pack, top[0].name); }
        track('industry_matched', { clues: clues.length, found: top.length });
      })
      .finally(() => { if (live) setMatching(false); });
    return () => { live = false; };
  }, [step, clues]);
  const pickPain = (key: string) => {
    setPain(key);
    const known = new Set(PICKABLE.map((p) => p.key));
    const add = (PAINS.find((p) => p.key === key)?.modules || []).filter((k) => known.has(k));
    setTouched(true);
    setModules((m) => Array.from(new Set([...m, ...add])));
    track('pain_picked', { key });
  };
  // An error belongs to the step it happened on
  useEffect(() => { setError(''); setSub(0); }, [step]);
  // An industry that was already installed still suggests its modules
  useEffect(() => {
    if (step !== 5 || !industry || modules.length !== ALWAYS.length) return;
    const label = overview?.industries.find((i) => i.code === industry)?.name || '';
    const extra = SUGGEST.find(([re]) => re.test(`${industry} ${label}`))?.[1] || [];
    const known = new Set(PICKABLE.map((p) => p.key));
    if (extra.length) setModules((m) => Array.from(new Set([...m, ...extra.filter((k) => known.has(k))])));
  }, [step]);
  useEffect(() => { const t = setTimeout(() => setBoot(false), 1800); return () => clearTimeout(t); }, []);

  useEffect(() => {
    getSupabase().auth.getSession().then(({ data }) => {
      if (!data.session) return router.replace('/login');
      setReady(true);
      api.get('/api/invites').then(setInvites).catch(() => setInvites([]));
      // "Add a company" opens this with ?new=1: always a new company, never the current one
      if (new URLSearchParams(window.location.search).get('new') === '1') return;
      api.get('/api/me').then((me) => {
        if (me?.tenant?.id) {
          setTenantId(me.tenant.id);
          setName(me.tenant.name || '');
        }
      }).catch(() => undefined);
    });
  }, []);

  useEffect(() => {
    if (step !== 0) return;
    const t = setInterval(() => setHello((h) => (h + 1) % HELLOS.length), 1600);
    return () => clearInterval(t);
  }, [step]);

  useEffect(() => { if (ready && !boot) track('step_view'); }, [step, ready, boot]);

  const loadOverview = async () => {
    const d = await rpc<Overview>('accounting', 'setup_overview');
    setOverview(d);
    setCountry((v) => v || d.installed.find((p) => p.kind === 'country')?.code || '');
    setIndustry((v) => v || d.installed.find((p) => p.kind === 'industry')?.code || '');
    return d;
  };

  useEffect(() => {
    if (!scanning) return;
    const t = setInterval(() => setScan((n) => Math.min(n + 1, SCAN.length - 1)), 9000);
    return () => clearInterval(t);
  }, [scanning]);

  const runResearch = async (event?: FormEvent) => {
    event?.preventDefault();
    setScanning(true);
    setScan(0);
    setError('');
    try {
      const { data } = await getSupabase().auth.getSession();
      const r = await fetch('/api/onboarding/research', {
        method: 'POST',
        headers: { 'content-type': 'application/json', authorization: `Bearer ${data.session?.access_token || ''}` },
        body: JSON.stringify({ website, name, hints, competitors: named.split(',').map((x) => x.trim()).filter(Boolean) })
      });
      const json = await r.json().catch(() => ({}));
      if (!r.ok) throw new Error(json.error || 'Research didn’t work. Try again.');
      setFound(json);
      if (json.profile?.dna) setDna({ ...EMPTY_DNA, ...json.profile.dna, answers: {} });
      // Depth follows complexity unless the owner picked one: groups get Enterprise, multi-site gets Smart
      const g = json.profile?.dna || {};
      if (!depthPicked) setDepth(g.countries > 2 || g.locations === 'many' ? 'enterprise' : g.locations === 'few' || g.countries > 1 || g.manufactures ? 'smart' : 'quick');
      track('research_done', { competitors: json.competitors?.length || 0, offerings: json.profile?.offerings?.length || 0 });
      if (json.profile?.name && !tenantId) setName((v) => v || json.profile.name);
      const nums = String(json.profile?.size_hint || '').match(/\d[\d,]*/g)?.map((x: string) => parseInt(x.replace(/,/g, ''), 10)) || [];
      const n = nums.length ? nums[nums.length - 1] : 0;
      if (n) setSize(n <= 1 ? 'Just me' : n <= 10 ? '2-10' : n <= 50 ? '11-50' : n <= 200 ? '51-200' : n <= 1000 ? '201-1000' : '1000+');
      const focus: string[] = (json.edge?.erp_focus || []).flatMap((f: string) => FOCUS.filter(([re]) => re.test(f)).map(([, k]) => k));
      const known = new Set(PICKABLE.map((p) => p.key));
      setModules((m) => Array.from(new Set([...m, ...focus.filter((k) => known.has(k))])));
    } catch (err: any) {
      setError(err.message);
      track('research_failed', { message: String(err.message || '').slice(0, 120) });
    }
    setScanning(false);
  };

  const editProfile = (patch: Partial<Research['profile']>) => setFound((f) => (f ? { ...f, profile: { ...f.profile, ...patch } } : f));
  const dropComp = (domain: string) => setFound((f) => (f ? { ...f, competitors: f.competitors.filter((c) => c.domain !== domain) } : f));
  const pushComp = () => {
    const d = addComp.trim().replace(/^https?:\/\//, '').replace(/^www\./, '').split('/')[0].toLowerCase();
    if (!d || !found || found.competitors.some((c) => c.domain === d)) return;
    setFound({ ...found, competitors: [...found.competitors, { name: d.split('.')[0], domain: d, why: 'Added by you', strength: '', weakness: '' }] });
    setAddComp('');
  };

  const guard = async (fn: () => Promise<void>) => {
    setBusy(true);
    setError('');
    try { await fn(); } catch (err: any) { setError(err.message || 'Something went wrong'); }
    setBusy(false);
  };

  const accept = (invite: any) => guard(async () => openCompany(await api.post(`/api/invites/${invite.id}/accept`, {})));

  const saveCompany = (event: FormEvent) => {
    event.preventDefault();
    guard(async () => {
      let id = tenantId;
      if (!id) {
        const company = await api.post('/api/tenants', { name: name.trim() });
        id = company.id;
        setTenantId(id);
      }
      rememberCompany(id);
      const d = await loadOverview();
      // Prefill from research: country by code, industry by the closest name
      const pc = found?.profile.country;
      if (pc && d.countries.some((c) => c.country === pc)) setCountry((v) => v || pc);
      const words = `${found?.profile.industry || ''} ${found?.profile.summary || ''}`.toLowerCase();
      const hit = words.trim() ? d.industries.find((i) => i.name.toLowerCase().split(/[^a-z]+/).some((w) => w.length > 3 && words.includes(w))) : undefined;
      if (hit && !industry) pickIndustry(hit.code, hit.name);
      // With research, the AI has already chosen country, industry and modules: show one plan to confirm
      const sure = found && ((pc && d.countries.some((c) => c.country === pc)) || d.installed.some((p) => p.kind === 'country'));
      setFast(Boolean(sure && depth === 'quick'));
      setStep(3);
    });
  };

  const countries = useMemo(() => {
    const q = search.trim().toLowerCase();
    return (overview?.countries || []).filter((c) => !q || c.name.toLowerCase().includes(q) || c.country.toLowerCase() === q);
  }, [overview, search]);

  const pickIndustry = (code: string, label: string) => {
    setIndustry(code);
    const extra = SUGGEST.find(([re]) => re.test(`${code} ${label}`))?.[1] || [];
    const known = new Set(PICKABLE.map((p) => p.key));
    setModules(Array.from(new Set([...ALWAYS, ...extra.filter((k) => known.has(k))])));

    // Show trade upsell modal on first trade pick if on free/starter plan and not shown yet
    if (!industry && !tradeUpsellShown && tenantId) {
      setTradeUpsellShown(true);
      // Check current plan - rpc with default withTenant=true automatically adds p_tenant
      rpc('sysadmin', 'tenant_plan', {})
        .then((plan: string) => {
          setPlanForUpsell(plan as 'free' | 'starter' | 'pro');
          // Only show for free and starter plans
          if (plan === 'free' || plan === 'starter') {
            setShowTradeUpsell(true);
          }
        })
        .catch(() => {
          setPlanForUpsell('free');
          setShowTradeUpsell(true);
        });
    }
  };

  const toggle = async (key: string) => { const next = await switchModule(key, modules); if (next === modules) return false; setTouched(true); setModules(next); return true; };

  const handleAddTrade = async (tradeCode: string) => {
    if (!tenantId) throw new Error('No company selected');
    // Add trade to tenant_classification
    await rpc('accounting', 'add_secondary_trade', { p_tenant: tenantId, p_trade: tradeCode });
    track('trade_upsell_added', { trade: tradeCode });
  };

  const handleUpgradePlan = (plan: 'starter' | 'pro') => {
    setShowTradeUpsell(false);
    // Redirect to plan-select page with the target plan
    router.push(`/onboarding/plan-select?upgrade=${plan}&company=${tenantId}`);
  };

  // Rules turn the Business DNA into a tier and a reason per module; the owner accepts or rejects each
  const recs = useMemo(() => {
    const focus: string[] = (found?.edge.erp_focus || []).flatMap((f) => FOCUS.filter(([re]) => re.test(f)).map(([, k]) => k));
    return recommend(dna, { industry: `${industry} ${overview?.industries.find((i) => i.code === industry)?.name || ''} ${found?.profile.industry || ''}`, focus }, new Set(PICKABLE.map((p) => p.key)));
  }, [dna, industry, found, overview]);
  useEffect(() => {
    if (touched || !found) return;
    setModules(recs.filter((x) => x.tier === 'required' || x.tier === 'recommended').map((x) => x.key));
  }, [recs, touched, found]);
  const answer = (id: string, value: string) => { setTouched(false); setDna((d) => applyAnswer(d, id, value)); track('question_answered', { id, value }); };
  const questions = QUESTIONS.filter((q) => q.when(dna));
  const tierCount = (t: Tier) => recs.filter((x) => x.tier === t && modules.includes(x.key)).length;

  const Questions = () => (
    <div className={s.qs}>
      {questions.map((q) => (
        <fieldset key={q.id} className={s.q}>
          <legend>{q.ask}</legend>
          <div className={s.qOpts}>
            {q.options.map(([v, label]) => (
              <button key={v} type="button" aria-pressed={dna.answers?.[q.id] === v} className={`${s.qOpt} ${dna.answers?.[q.id] === v ? s.qOn : ''}`} onClick={() => answer(q.id, v)}>{label}</button>
            ))}
          </div>
        </fieldset>
      ))}
    </div>
  );

  // Saves the whole setup to the company profile (the same call replaces it, so it always sends everything).
  // Priority, plan and opening cash live inside the profile, since the table has no columns for them.
  const saveSetup = (list: string[]) => rpc('accounting', 'save_company_profile', { p_tenant: tenantId, p_data: {
    website: found?.website || website.trim(),
    profile: { ...(found?.profile || { name }), priority: pain || null, plan_30_60_90: painInfo?.plan || null,
      opening_cash: parseAmount(cash) || null, industry_type: template?.code || null },
    competitors: found?.competitors || [], edge: found?.edge || {}, sources: found?.sources || [], modules: list, team_size: size
  } });

  const say = (text: string, state: LogLine['state'] = 'wait') => setLog((l) => [...l, { text, state }]);
  const settle = (state: LogLine['state']) => setLog((l) => l.map((line, i) => (i === l.length - 1 ? { ...line, state } : line)));

  const provision = async () => {
    setStep(9);
    setLog([]);
    setMade([]);
    setStarted(Date.now());
    setClock(0);
    setDone(false);
    const task = async (text: string, fn: () => Promise<unknown>) => {
      say(text);
      try { await fn(); settle('ok'); } catch (err: any) { settle('bad'); say(err.message || 'Failed', 'bad'); }
    };
    if (country) await task(`Installing ${countryName} taxes, chart of accounts and holidays`, () => rpc('accounting', 'install_country_pack', { p_country: country }));
    if (taxNumber.trim()) await task(`Saving your ${taxLabel} for invoices`, () => rpc('accounting', 'set_tax_number', { p_tax_number: taxNumber.trim() }));
    if (template) await task(`Setting up ErpJoy for ${template.name}: products, accounts and best practices`, () => rpc('accounting', 'install_industry_template', { p_code: template.code }));
    else if (industry) await task(`Adding the ${industryName} playbook`, () => rpc('accounting', 'install_industry_pack', { p_code: industry }));
    await task(found ? `Teaching the Brain about ${found.profile.name || name} and ${found.competitors.length} ${found.competitors.length === 1 ? 'competitor' : 'competitors'}` : 'Saving your company profile', async () => {
      await saveSetup(modules);
      try { window.localStorage.setItem(PROFILE_KEY, JSON.stringify({ ...found, saved_at: new Date().toISOString() })); } catch { /* cache only */ }
    });
    await task(`Switching on ${modules.length} modules`, async () => {
      if (tenantId) setFocusModules(tenantId, modules);
      // The sidebar opens on the chosen modules only; everything else stays folded under "More modules"
      try { window.localStorage.setItem('getly:sidebar-more', '0'); } catch { /* preference only */ }
    });
    for (const m of team.filter((t) => t.email.trim())) {
      await task(`Inviting ${m.email}`, () => api.post('/api/team/invites', { email: m.email.trim(), role: m.role }));
    }
    if (found && (auto.currency || auto.items || auto.competitors)) {
      const offerings = auto.items ? found.profile.offerings : [];
      const comps = auto.competitors ? found.competitors : [];
      const parts = [offerings.length ? `${offerings.length} products and services` : '', comps.length ? `${comps.length} ${comps.length === 1 ? 'competitor' : 'competitors'} to watch in CRM` : ''].filter(Boolean);
      await task(`Building your catalogue and CRM${parts.length ? `: ${parts.join(', ')}` : ''}`, async () => {
        const r: any = await rpc('accounting', 'ai_install', { p_plan: {
          currency: auto.currency ? found.profile.currency : '', offerings, competitors: comps, industry: found.profile.industry
        } });
        const out: string[] = [];
        if (r?.currency) out.push(`Base currency set to ${r.currency}`);
        if (r?.items) out.push(`${r.items} products and services added to your catalogue`);
        if (r?.competitors) out.push(`${r.competitors} ${r.competitors === 1 ? 'competitor' : 'competitors'} added to CRM`);
        setMade((m) => [...m, ...out]);
      });
    }
    if (found && auto.discovery) setMade((m) => [...m, 'Discovery knows your offer and ideal customer']);
    if (found?.edge.moves.length) setMade((m) => [...m, `${found.edge.moves.length} moves on your Day-1 plan in Today`]);
    await task('Waking the Brain: reading your books, people and pipeline', () => loadOverview());
    if (auto.brain) {
      // Thinking can take a minute, so it carries on in the background; ideas land on Today
      await task('Asking the Brain for its first ideas (you approve every one)', async () => {
        const think = api.post('/api/brain/think', {}).then(() => 'done', () => 'background');
        const first = await Promise.race([think, new Promise((res) => setTimeout(() => res('background'), 20000))]);
        setMade((m) => [...m, first === 'done' ? 'First Brain ideas waiting for your approval' : 'The Brain is thinking; its first ideas will appear on Today']);
      });
    }
    setDone(true);
  };

  const tally = (country ? 1 : 0) + (industry ? 1 : 0) + modules.length + made.reduce((n, m) => n + (parseInt(m, 10) || 1), 0);
  useEffect(() => { if (done) track('install_done', { tally, modules, ai: made }); }, [done]);

  const countryName = overview?.countries.find((c) => c.country === country)?.name || country;
  const taxLabel = country === 'AE' ? 'Tax Registration Number (TRN)' : ['SA', 'GB', 'BH', 'OM', 'EG'].includes(country) ? 'VAT number' : 'tax or VAT number';
  const taxNumberProblem = country === 'AE' && taxNumber.trim() !== '' && !/^\d{15}$/.test(taxNumber.replace(/\s/g, '')) ? 'A UAE TRN is 15 digits.' : '';
  const industryName = overview?.industries.find((i) => i.code === industry)?.name || industry;
  const okCount = log.filter((l) => l.state === 'ok').length;

  if (!ready || boot) return (
    <div className={s.boot} aria-busy="true" aria-label="Starting Getly">
      <div className={s.logo}>G</div>
      <div className={s.bootBar}><div className={s.bootFill} /></div>
    </div>
  );

  const canNext = [true, true, false, Boolean(pain), true, modules.length > 0, true, Boolean(country), Boolean(country), done, true, true][step];
  const phase = PHASES.findIndex((p) => p.screens.includes(step));
  // Quick Start with research skips Blueprint and Compliance: the AI has chosen them, shown on the Cash plan
  const subs = step === 1 && found && !scanning ? 3 : step === 5 && questions.length > 0 ? 2 : step === 8 ? (found ? 3 : 2) : 1;
  const next = () => (sub < subs - 1 ? setSub(sub + 1) : setStep(step === 3 && fast ? 8 : step + 1));
  const back = () => (sub > 0 ? setSub(sub - 1) : setStep(step === 8 && fast ? 3 : step - 1));

  return (
    <div className={s.desk}>
      {showTradeUpsell && industry && (
        <TradeUpsellModal
          firstTrade={industry}
          firstTradeName={overview?.industries.find((i) => i.code === industry)?.name || industry}
          onClose={() => setShowTradeUpsell(false)}
          onUpgrade={handleUpgradePlan}
          onAddTrade={handleAddTrade}
          plan={planForUpsell}
          tradesUsed={1}
          tradesLimit={planForUpsell === 'free' ? 1 : planForUpsell === 'starter' ? 5 : null}
        />
      )}
      <main className={s.window} aria-labelledby="setup-title">
        <div className={s.titlebar}>
          <span className={`${s.light} ${s.red}`} /><span className={`${s.light} ${s.yellow}`} /><span className={`${s.light} ${s.green}`} />
          <div className={s.wtitle} id="setup-title">Getly Setup Assistant — {STEPS[step]}</div>
        </div>
        <ol className={s.phases} aria-label="Setup phases">
          {PHASES.map((p, i) => (
            <li key={p.name} className={i === phase ? s.phaseOn : i < phase ? s.phaseDone : ''} aria-current={i === phase ? 'step' : undefined}>
              <strong>{i < phase ? '✓' : i + 1} {p.name}</strong><small>{p.from}</small>
            </li>
          ))}
        </ol>

        <div className={s.body}>
          <section className={s.pane} key={step} aria-live="polite">
            {step === 0 && (
              <>
                <p className={s.hello} lang="und">{HELLOS[hello]}</p>
                <h1 className={s.h}>Welcome to Getly</h1>
                <p className={s.sub}>One brain, one ERP. In about two minutes we will set up your company, your local taxes, the modules you need and your team, then the Brain takes over.</p>
                <div className={s.depths} role="radiogroup" aria-label="How deep should setup go">
                  {DEPTHS.map(([key, title, line]) => (
                    <button key={key} type="button" role="radio" aria-checked={depth === key} className={`${s.depth} ${depth === key ? s.depthOn : ''}`} onClick={() => { setDepth(key); setDepthPicked(true); }}>
                      <strong>{title}</strong><small>{line}</small>
                    </button>
                  ))}
                </div>
                {depth === 'enterprise' && <p className={s.sub} style={{ fontSize: 13 }}>We’ll set up your first company now, then our team helps you add the other entities, countries and approvals. Nothing is charged without a quote you approve.</p>}
                {invites.map((invite) => (
                  <div className={s.card} key={invite.id} style={{ marginBottom: 10 }}>
                    You've been invited to <strong>{invite.company}</strong> as {invite.role}.{' '}
                    <button className="primary" disabled={busy} onClick={() => accept(invite)}>Join {invite.company}</button>
                  </div>
                ))}
              </>
            )}

            {step === 1 && (
              <>
                {!found && !scanning && (
                  <form onSubmit={runResearch} id="research-form">
                    <div className={s.glyph}><Icon name="search" size={28} /></div>
                    <h1 className={s.h}>Let’s get to know your company</h1>
                    <p className={s.sub}>Give us your website. We read it, find your competitors and work out where you can win, so Getly fits your business from day one. You check everything before it’s used.</p>
                    <label className={s.field}>Your website
                      <input required autoFocus inputMode="url" value={website} onChange={(e) => setWebsite(e.target.value)} placeholder="acme.com" />
                    </label>
                    <label className={s.field}>In a sentence, what do you do? (optional, helps a lot)
                      <input value={hints} onChange={(e) => setHints(e.target.value)} placeholder="We sell spare parts to garages across the UAE" />
                    </label>
                    <label className={s.field}>Competitors you know (optional, comma separated)
                      <input value={named} onChange={(e) => setNamed(e.target.value)} placeholder="rival.com, other.ae" />
                    </label>
                  </form>
                )}
                {scanning && (
                  <>
                    <div className={`${s.glyph} ${s.pulse}`}><Icon name="search" size={28} /></div>
                    <h1 className={s.h}>Researching {website}…</h1>
                    <p className={s.sub}>This takes up to a minute. Public pages only, and every fact is linked to its source.</p>
                    <ul className={s.log}>
                      {SCAN.slice(0, scan + 1).map((line, i) => (
                        <li key={line} className={i < scan ? s.ok : s.wait}><span aria-hidden>{i < scan ? '✓' : '◌'}</span><span style={{ color: 'var(--text)' }}>{line}</span></li>
                      ))}
                    </ul>
                  </>
                )}
                {found && !scanning && (
                  <div className={s.scroll}>
                    {sub === 0 && <>
                    <h1 className={s.h}>Here’s what we found</h1>
                    <p className={s.sub}>Fix anything that’s wrong. This is what the Brain will work from.</p>
                    <label className={s.field}>What you do
                      <textarea rows={3} value={found.profile.summary} onChange={(e) => editProfile({ summary: e.target.value })} />
                    </label>
                    <div className={s.two}>
                      <label className={s.field}>Industry<input value={found.profile.industry} onChange={(e) => editProfile({ industry: e.target.value })} /></label>
                      <label className={s.field}>Who buys<input value={found.profile.customers} onChange={(e) => editProfile({ customers: e.target.value })} /></label>
                    </div>
                    {found.profile.offerings.length > 0 && <div className={s.chips} style={{ marginBottom: 14 }}>{found.profile.offerings.map((o) => <span className={s.chip} key={o}>{o}</span>)}</div>}
                    </>}
                    {sub === 1 && <>
                    <h1 className={s.h}>Your competitors</h1>
                    <p className={s.sub}>Remove any that aren’t real rivals and add the ones we missed.</p>
                    <div className={s.comps}>
                      {found.competitors.length === 0 && <p className="muted">We didn’t find any. Add the ones you know below.</p>}
                      {found.competitors.map((c) => (
                        <div className={s.comp} key={c.domain}>
                          <div className={s.compHead}>
                            <strong>{c.name}</strong>
                            <a href={`https://${c.domain}`} target="_blank" rel="noreferrer noopener" className="muted">{c.domain}</a>
                            <button type="button" className="ghost" aria-label={`Remove ${c.name}`} onClick={() => dropComp(c.domain)}>✕</button>
                          </div>
                          {c.why && <small>{c.why}</small>}
                          {c.strength && <small className={s.ok}>+ {c.strength}</small>}
                          {c.weakness && <small className={s.bad}>− {c.weakness}</small>}
                        </div>
                      ))}
                    </div>
                    <div className={s.addRow}>
                      <input placeholder="Add a competitor’s website" aria-label="Add a competitor" value={addComp} onChange={(e) => setAddComp(e.target.value)}
                        onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); pushComp(); } }} />
                      <button type="button" className="ghost" onClick={pushComp}>Add</button>
                    </div>
                    </>}
                    {sub === 2 && <>
                    <h1 className={s.h}>Where you can win</h1>
                    {(found.edge.moves.length > 0 || found.edge.gaps.length > 0) && (
                      <div className={s.edge}>
                        {found.edge.position && <p>{found.edge.position}</p>}
                        {found.edge.gaps.length > 0 && <><strong>Gaps to close</strong><ul>{found.edge.gaps.map((g) => <li key={g}>{g}</li>)}</ul></>}
                        {found.edge.moves.length > 0 && <><strong>Moves</strong><ol>{found.edge.moves.map((m) => <li key={m}>{m}</li>)}</ol></>}
                      </div>
                    )}
                    {found.sources.length > 0 && (
                      <details style={{ marginTop: 12 }}>
                        <summary className="muted">{found.sources.length} sources</summary>
                        <ul>{found.sources.map((x) => <li key={x.url}><a href={x.url} target="_blank" rel="noreferrer noopener">{x.title || x.url}</a></li>)}</ul>
                      </details>
                    )}
                    {!found.edge.moves.length && !found.edge.gaps.length && <p className={s.sub}>No clear gaps yet. The Brain keeps looking once you’re live.</p>}
                    <button type="button" className="ghost" style={{ marginTop: 12 }} onClick={() => setFound(null)}>Research again</button>
                    </>}
                  </div>
                )}
              </>
            )}

            {step === 2 && (
              <form onSubmit={saveCompany} id="company-form">
                <div className={s.glyph}><Icon name="accounting" size={28} /></div>
                <h1 className={s.h}>{tenantId ? 'Your company' : 'Name your company'}</h1>
                <p className={s.sub}>This is the name on your invoices, payslips and reports. You can change it later.</p>
                <label className={s.field}>Company name
                  <input required autoFocus value={name} disabled={Boolean(tenantId)} onChange={(e) => setName(e.target.value)} placeholder="Acme Trading LLC" />
                </label>
                <label className={s.field}>How many people work there?
                  <select value={size} onChange={(e) => setSize(e.target.value)}>
                    {['Just me', '2-10', '11-50', '51-200', '201-1000', '1000+'].map((o) => <option key={o}>{o}</option>)}
                  </select>
                </label>
              </form>
            )}

            {step === 3 && (
              <>
                <div className={s.glyph}><Icon name="sparkle" size={28} /></div>
                <h1 className={s.h}>What should we fix first?</h1>
                <p className={s.sub}>Start with the one problem that costs you most. We set up the modules that fix it and build your 30/60/90-day plan around it.</p>
                <div className={s.grid} role="radiogroup" aria-label="Your top priority">
                  {PAINS.map((p) => (
                    <button key={p.key} type="button" role="radio" aria-checked={pain === p.key} className={`${s.tile} ${pain === p.key ? s.tileOn : ''}`} onClick={() => pickPain(p.key)}>
                      <strong>{p.label}</strong><small>{p.line}</small>
                    </button>
                  ))}
                </div>
              </>
            )}

            {step === 7 && (
              <>
                <h1 className={s.h}>Where is your company based?</h1>
                <p className={s.sub}>We set up the local tax, accounting and payroll rules so you comply from day one.</p>
                {country && (
                  <ul className={s.log} style={{ marginBottom: 12 }} aria-label="What the country pack switches on">
                    {CONTROLS.map((c) => <li key={c} className={s.ok}><span aria-hidden>✓</span><span style={{ color: 'var(--text)' }}>{c}</span></li>)}
                  </ul>
                )}
                <input type="search" placeholder="Search countries" value={search} onChange={(e) => setSearch(e.target.value)} aria-label="Search countries" style={{ marginBottom: 10 }} />
                <div className={s.list} role="listbox" aria-label="Countries">
                  {countries.map((c) => (
                    <button key={c.country} type="button" role="option" aria-selected={c.country === country}
                      className={`${s.row} ${c.country === country ? s.rowOn : ''}`} onClick={() => setCountry(c.country)}>
                      {c.name}<span className={s.rowMeta}>{c.currency} · {c.status === 'verified' ? 'Verified' : 'Starter'}</span>
                    </button>
                  ))}
                  {countries.length === 0 && <p className="muted" style={{ padding: 14 }}>No country matches.</p>}
                </div>
                {country && (
                  <label style={{ display: 'block', marginTop: 14 }}>
                    {taxLabel.charAt(0).toUpperCase() + taxLabel.slice(1)} (optional)
                    <input value={taxNumber} maxLength={40} inputMode={country === 'AE' ? 'numeric' : undefined}
                      onChange={(e) => setTaxNumber(e.target.value)} placeholder="Printed on your invoices. Leave empty if you aren't registered." />
                    {taxNumberProblem && <span className="muted small">{taxNumberProblem}</span>}
                  </label>
                )}
              </>
            )}

            {step === 4 && (
              <>
                {(matching || matches.length > 0) && !browseAll ? (
                  <>
                    <h1 className={s.h}>{matching ? 'Finding your business…' : 'Is this your business?'}</h1>
                    <p className={s.sub}>{matching ? 'Matching what you told us against 1,339 business types.' : `The closest matches to ${found?.website || 'what you told us'}. We picked the best one; tap another if it fits better.`}</p>
                    <div className={s.matches} role="radiogroup" aria-label="Closest business types">
                      {matching && [0, 1, 2].map((i) => <div key={i} className={s.matchSkel} />)}
                      {!matching && matches.map((h, i) => (
                        <button key={h.code} type="button" role="radio" aria-checked={template?.code === h.code}
                          className={`${s.match} ${template?.code === h.code ? s.matchOn : ''}`}
                          onClick={() => { setTemplate({ code: h.code, name: h.name }); if (h.pack) pickIndustry(h.pack, h.name); track('industry_match_picked', { rank: i + 1, code: h.code }); }}>
                          <span className={s.matchCheck} aria-hidden>{template?.code === h.code ? '✓' : ''}</span>
                          <span><strong>{h.name}</strong><small>{h.path}</small></span>
                          {i === 0 && <em className={s.matchBest}>Best match</em>}
                        </button>
                      ))}
                    </div>
                    {!matching && <button type="button" className={`ghost ${s.linkish}`} onClick={() => setBrowseAll(true)}>Not quite? Search all business types</button>}
                  </>
                ) : (
                <>
                <h1 className={s.h}>What does your company do?</h1>
                <p className={s.sub}>Type your business in your own words and we set Getly up for exactly that: products, accounts, best practices and a go-live checklist.</p>
                {matches.length > 0 && <button type="button" className={`ghost ${s.linkish}`} style={{ marginBottom: 10 }} onClick={() => setBrowseAll(false)}>← Back to your 5 best matches</button>}
                <div style={{ marginBottom: 14 }}>
                  <BusinessFinder value={template?.code} autoFocus onPick={(h) => { setTemplate({ code: h.code, name: h.name }); if (h.pack) pickIndustry(h.pack, h.name); }} />
                  {template && <p className={s.sub} style={{ marginTop: 6 }}>Selected: <strong>{template.name}</strong></p>}
                </div>
                <div className={s.grid}>
                  {(overview?.industries || []).map((i) => (
                    <button key={i.code} type="button" aria-pressed={i.code === industry}
                      className={`${s.tile} ${i.code === industry ? s.tileOn : ''}`} onClick={() => { setTemplate(null); pickIndustry(i.code, i.name); }}>
                      <strong>{i.name}</strong><small>{i.summary}</small>
                    </button>
                  ))}
                </div>
                </>
                )}
              </>
            )}

            {step === 5 && (
              <>
                {sub === 0 && questions.length > 0 ? (<>
                <h1 className={s.h}>How do you work today?</h1>
                <p className={s.sub}>A few questions. Your answers decide which modules we recommend next.</p>
                <div className={s.scroll}><Questions /></div>
                </>) : (<>
                <h1 className={s.h}>Your modules, explained</h1>
                <p className={s.sub}>Each module with why it’s here. Accept or turn off any of them.</p>
                <div className={s.scroll}>
                  <ul className={s.recs}>
                    {recs.map((x) => {
                      const p = PICKABLE.find((m) => m.key === x.key)!;
                      const on = modules.includes(x.key);
                      return (
                        <li key={x.key} className={`${s.rec} ${on ? s.recOn : ''}`}>
                          <Icon name={p.icon} size={20} />
                          <span><strong>{p.name}</strong> <em className={s[`t_${x.tier}`]}>{TIER_LABEL[x.tier]}</em><small>{x.why}. {x.does}.</small></span>
                          <button type="button" className={on ? 'ghost' : 'primary'} aria-pressed={on} onClick={async () => { if (await toggle(x.key)) track(on ? 'module_rejected' : 'module_accepted', { key: x.key, tier: x.tier }); }}>{on ? 'On' : 'Add'}</button>
                        </li>
                      );
                    })}
                  </ul>
                </div>
                </>)}
              </>
            )}

            {step === 6 && (
              <>
                <h1 className={s.h}>Bring your team</h1>
                <p className={s.sub}>They join the moment they sign up with this email. Skip this if it's just you for now.</p>
                {team.map((m, i) => (
                  <div className={s.invite} key={i}>
                    <input type="email" placeholder="name@company.com" aria-label={`Email ${i + 1}`} value={m.email}
                      onChange={(e) => setTeam((t) => t.map((x, j) => (j === i ? { ...x, email: e.target.value } : x)))} />
                    <select aria-label={`Role ${i + 1}`} value={m.role} onChange={(e) => setTeam((t) => t.map((x, j) => (j === i ? { ...x, role: e.target.value } : x)))}>
                      <option value="admin">Admin</option><option value="accountant">Accountant</option><option value="viewer">Viewer</option>
                    </select>
                    <button type="button" className="ghost" aria-label="Remove" onClick={() => setTeam((t) => (t.length > 1 ? t.filter((_, j) => j !== i) : [{ email: '', role: 'accountant' }]))}>✕</button>
                  </div>
                ))}
                <button type="button" className="ghost" onClick={() => setTeam((t) => [...t, { email: '', role: 'viewer' }])} style={{ justifySelf: 'start' }}>+ Add another</button>
              </>
            )}

            {step === 8 && (
              <div className={s.scroll}>
                {sub === 0 && <>
                <div className={s.glyph}><Icon name="finance" size={28} /></div>
                <h1 className={s.h}>Cash first, then go live</h1>
                <p className={s.sub}>How much cash is in the bank today? It becomes the starting point of your cash dashboard. You can connect your bank after setup.</p>
                <label className={s.field}>Cash in the bank today (optional)
                  <input inputMode="decimal" value={cash} onChange={(e) => setCash(e.target.value)} placeholder="25,000" />
                </label>
                <div className={s.qOpts} role="radiogroup" aria-label="Setup depth" style={{ marginBottom: 8 }}>
                  {DEPTHS.map(([key, title]) => (
                    <button key={key} type="button" role="radio" aria-checked={depth === key} className={`${s.qOpt} ${depth === key ? s.qOn : ''}`} onClick={() => { setDepth(key); setDepthPicked(true); }}>{title}</button>
                  ))}
                </div>
                {depth === 'enterprise' && <p className="muted" style={{ fontSize: 13 }}>Looks like a group. We set up this company now; our team helps add the other entities, countries and approvals.</p>}
                </>}
                {sub === 1 && <>
                <h1 className={s.h}>Your setup plan</h1>
                <p className={s.sub}>{found ? `We worked this out from ${found.website}. Check it, untick anything you don’t want, then install.` : 'Check your choices, then install.'} Every change is listed afterwards and can be undone.</p>
                <div className={s.plan}>
                  <button type="button" className={s.planRow} onClick={() => setStep(3)}><span>Priority</span><strong>{painInfo?.label || 'Choose…'}</strong><small>Shapes your 30/60/90-day plan · Change</small></button>
                  <button type="button" className={s.planRow} onClick={() => setStep(7)}><span>Country</span><strong>{countryName || 'Choose…'}</strong><small>Taxes, chart of accounts, holidays · Change</small></button>
                  <button type="button" className={s.planRow} onClick={() => setStep(4)}><span>Industry</span><strong>{industryName || 'None yet'}</strong><small>Playbook and agents · Change</small></button>
                  <button type="button" className={s.planRow} onClick={() => setStep(5)}><span>Modules</span><strong>{modules.length} switched on · {tierCount('required')} required, {tierCount('recommended')} recommended</strong><small>{PICKABLE.filter((p) => modules.includes(p.key)).slice(0, 5).map((p) => p.name).join(', ')} · Change</small></button>
                  <button type="button" className={s.planRow} onClick={() => setStep(6)}><span>Team</span><strong>{team.filter((t) => t.email.trim()).length || 'No'} invites</strong><small>Change</small></button>
                </div>
                {found && questions.length > 0 && depth === 'quick' && (
                  <>
                    <h2 className={s.h2}>Three quick questions</h2>
                    <p className="muted" style={{ fontSize: 13, marginTop: -6 }}>Only the ones that change your setup. Skip any.</p>
                    <Questions />
                  </>
                )}
                </>}
                {sub === 2 && found && (
                  <>
                    <h1 className={s.h}>The AI will also set up</h1>
                    <p className={s.sub}>Untick anything you don’t want. Every change is listed afterwards and can be undone.</p>
                    <div className={s.autos}>
                      {([
                        ['currency', `Base currency ${found.profile.currency || ''}`.trim(), 'Only if you have none yet', !!found.profile.currency],
                        ['items', `${found.profile.offerings.length} products and services`, found.profile.offerings.slice(0, 3).join(', ') || 'From your website', found.profile.offerings.length > 0],
                        ['competitors', `${found.competitors.length} ${found.competitors.length === 1 ? 'competitor' : 'competitors'} in CRM`, 'Tagged “competitor”, with their strengths and weaknesses', found.competitors.length > 0],
                        ['discovery', 'Your ideal customer in Discovery', found.profile.customers || 'So prospect research starts on the right foot', true],
                        ['brain', 'The Brain’s first ideas', 'Grounded in your market. Nothing happens until you approve', true]
                      ] as [Auto, string, string, boolean][]).filter(([, , , show]) => show).map(([key, title, line]) => (
                        <label key={key} className={`${s.auto} ${auto[key] ? s.autoOn : ''}`}>
                          <input type="checkbox" checked={auto[key]} onChange={() => setAuto((a) => ({ ...a, [key]: !a[key] }))} />
                          <span><strong>{title}</strong><small>{line}</small></span>
                        </label>
                      ))}
                    </div>
                    {found.edge.moves.length > 0 && <p className="muted" style={{ fontSize: 13 }}>Plus a Day-1 plan on Today with {found.edge.moves.length} moves to win against {found.competitors.slice(0, 2).map((c) => c.name).join(' and ') || 'your competitors'}.</p>}
                  </>
                )}
                <p className="muted" style={{ fontSize: 12 }}>Stays off until you choose: Brain autopilot, sending emails, moving money. Approvals stay on.</p>
              </div>
            )}

            {step === 9 && (
              <>
                <div className={`${s.glyph} ${done ? '' : s.pulse}`}><Icon name="brain" size={28} /></div>
                <h1 className={s.h}>{done ? 'All set. Your business is ready.' : 'Getting your business ready…'}</h1>
                {!done && <p className={s.eta}>{auto.brain ? 'Usually under a minute' : 'A few seconds'} · {clock}s so far</p>}
                <p className={s.sub}>{done ? 'The Brain now watches your books, people and pipeline, and will bring you ideas on Today.' : 'Keep this window open. Every step is listed as it happens.'}</p>
                <div className={s.progress} role="progressbar" aria-valuenow={done ? 100 : Math.round((okCount / Math.max(log.length + 1, 1)) * 100)} aria-valuemin={0} aria-valuemax={100}>
                  <div className={s.bar} style={{ width: done ? '100%' : `${Math.min(95, (okCount / Math.max(log.length + 1, 1)) * 100)}%` }} />
                </div>
                <ul className={s.log}>
                  {log.map((l, i) => (
                    <li key={i} className={s[l.state]}>
                      <span aria-hidden>{l.state === 'ok' ? '✓' : l.state === 'bad' ? '!' : '◌'}</span>
                      <span style={{ color: 'var(--text)' }}>{l.text}</span>
                    </li>
                  ))}
                </ul>
                {done && made.length > 0 && (
                  <div className={s.edge}>
                    <strong className={s.tally}>{tally} things set up for you</strong>
                    <ul>{made.map((m) => <li key={m}>{m}</li>)}</ul>
                    <small className="muted">Review or undo any of it in Setup › Company profile.</small>
                  </div>
                )}
              </>
            )}

            {step === 10 && (
              <>
                <div className={s.glyph}><Icon name="sparkle" size={28} /></div>
                <h1 className={s.h}>Your first win, in 60 seconds</h1>
                <p className={s.sub}>Companies that do one real thing on day one keep going. Pick one; Getly opens it ready to fill in.</p>
                <div className={s.grid}>
                  <button type="button" className={s.tile} onClick={() => { track('first_win', { kind: 'invoice' }); setPrefill('invoice', {}); rememberCompany(tenantId); window.location.assign('/dashboard/accounting?prepared=invoice'); }}>
                    <strong>Send your first invoice</strong><small>Get paid faster from day one</small>
                  </button>
                  <button type="button" className={s.tile} onClick={() => { track('first_win', { kind: 'customer' }); rememberCompany(tenantId); window.location.assign('/dashboard/accounting/customers?new=1'); }}>
                    <strong>Add your best customer</strong><small>The start of your CRM</small>
                  </button>
                  <button type="button" className={s.tile} onClick={() => { track('first_win', { kind: 'bank' }); rememberCompany(tenantId); window.location.assign('/dashboard/accounting/bank-feeds'); }}>
                    <strong>Connect your bank</strong><small>Live cash position, matched automatically</small>
                  </button>
                  <button type="button" className={s.tile} onClick={() => { track('first_win', { kind: 'import' }); rememberCompany(tenantId); window.location.assign('/dashboard/import'); }}>
                    <strong>Bring your data</strong><small>From Excel, QuickBooks or another system</small>
                  </button>
                </div>
              </>
            )}

            {step === 11 && (() => {
              const score = Math.min(100, 40 + (country ? 15 : 0) + (industry || template ? 15 : 0) + (pain ? 10 : 0) + (cash.trim() ? 10 : 0) + (team.some((t) => t.email.trim()) ? 10 : 0));
              const on = new Set([...modules, ...offered]);
              const offers = recs.filter((x) => !on.has(x.key)).slice(0, 8);
              const add = (key: string) => {
                setOffered((o) => [...o, key]);
                const all = Array.from(new Set([...modules, ...offered, key]));
                if (tenantId) setFocusModules(tenantId, all);
                saveSetup(all).catch(() => undefined);
                track('module_offer_added', { key });
              };
              return (
                <div className={s.scroll}>
                  <h1 className={s.h}>Mission Control</h1>
                  <p className={s.sub}>{name || 'Your company'} is live. Here is your plan, your health score and what to add next.</p>
                  <div className={s.plan}>
                    <div className={s.planRow}><span>Health</span><strong>{score} / 100</strong><small>Goes up as you connect your bank, invite your team and send invoices</small></div>
                    {(painInfo?.plan || ['Get your books and customers into Getly', 'Run your first month-end in Getly', 'Decide using live numbers, not spreadsheets']).map((g, i) => (
                      <div key={g} className={s.planRow}><span>Day {[30, 60, 90][i]}</span><strong>{g}</strong><small>{i === 0 ? 'Your daily briefing on Today tracks this' : 'Checked off automatically as you go'}</small></div>
                    ))}
                  </div>
                  {offers.length > 0 && (
                    <>
                      <h2 className={s.h2}>Recommended for {name || 'you'}</h2>
                      <ul className={s.recs}>
                        {offers.map((x) => {
                          const p = PICKABLE.find((m) => m.key === x.key)!;
                          return (
                            <li key={x.key} className={s.rec}>
                              <Icon name={p.icon} size={20} />
                              <span><strong>{p.name}</strong> <em className={s[`t_${x.tier}`]}>{TIER_LABEL[x.tier]}</em><small>{x.why}. {x.does}.</small></span>
                              <button type="button" className="primary" onClick={() => add(x.key)}>Add</button>
                            </li>
                          );
                        })}
                      </ul>
                    </>
                  )}
                  {offered.length > 0 && <p className="muted" style={{ fontSize: 13 }}>Added: {PICKABLE.filter((p) => offered.includes(p.key)).map((p) => p.name).join(', ')}. You can add or remove modules any time under More modules.</p>}
                </div>
              );
            })()}

            {error && <p className="error" role="alert" style={{ marginTop: 12 }}>{error}</p>}
          </section>

          <aside className={s.preview} aria-label="Your setup so far">
            <strong style={{ fontSize: 13 }}>Your Getly</strong>
            <dl className={s.card}>
              <dt>Company</dt><dd>{name || '—'}</dd>
              {website && <><dt>Website</dt><dd>{website}</dd></>}
              {found && <><dt>Competitors</dt><dd>{found.competitors.length ? found.competitors.map((c) => c.name).join(', ') : '—'}</dd></>}
              <dt>Country</dt><dd>{countryName || '—'}</dd>
              <dt>Industry</dt><dd>{industryName || '—'}</dd>
              <dt>Team</dt><dd>{size} · {team.filter((t) => t.email.trim()).length} invited</dd>
            </dl>
            <span className="muted" style={{ fontSize: 12 }}>Modules ({modules.length})</span>
            <div className={s.dock}>
              {PICKABLE.slice(0, 30).map((p) => (
                <span key={p.key} title={p.name} className={`${s.app} ${modules.includes(p.key) ? s.appOn : ''}`}><Icon name={p.icon} size={20} /></span>
              ))}
            </div>
          </aside>
        </div>

        <div className={s.footer}>
          <div className={s.dots} aria-label={`Step ${step + 1} of ${STEPS.length}`}>
            {STEPS.map((label, i) => <span key={label} className={`${s.dot} ${i === step ? s.dotOn : i < step ? s.dotDone : ''}`} />)}
          </div>
          {step > 0 && step < 9 && <button type="button" className="ghost" disabled={busy} onClick={back}>Back</button>}
          {step === 3 && !pain && <button type="button" className="ghost" onClick={next}>Skip</button>}
          {step === 10 && <button type="button" className="ghost" onClick={() => setStep(11)}>Later</button>}
          {step === 4 && !industry && <button type="button" className="ghost" onClick={() => setStep(5)}>Skip</button>}
          {step === 1 && !found && !scanning && <button type="button" className="ghost" onClick={() => setStep(2)}>Skip</button>}
          {step === 1 && !found ? (
            <button type="submit" form="research-form" className="primary" disabled={scanning || !website.trim()}>{scanning ? 'Researching…' : 'Research my company'}</button>
          ) : step === 2 ? (
            <button type="submit" form="company-form" className="primary" disabled={busy || !name.trim()}>{busy ? 'Creating…' : 'Continue'}</button>
          ) : step === 8 && sub === subs - 1 ? (
            <button type="button" className="primary" disabled={!country} onClick={provision}>Install and go live</button>
          ) : step === 11 ? (
            <button type="button" className="primary" onClick={() => { rememberCompany(tenantId); window.location.assign('/dashboard/today'); }}>Open Getly</button>
          ) : step === 10 ? null : (
            <button type="button" className="primary" disabled={!canNext && !(step === 8 && sub < subs - 1)} onClick={next}>{step === 0 ? 'Get started' : 'Continue'}{subs > 1 ? ` (${sub + 1}/${subs})` : ''}</button>
          )}
        </div>
      </main>
    </div>
  );
}
