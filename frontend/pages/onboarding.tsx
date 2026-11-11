// Setup Assistant: the first run after signup. One window, one question at a time,
// like a Mac's first boot. It creates the company, installs the country and
// industry packs, picks the modules to start with, invites the team and then
// hands over to the Brain on Today.
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useMemo, useState } from 'react';
import Icon from '@/components/Icon';
import { api, openCompany, rememberCompany } from '@/lib/api';
import { rpc } from '@/lib/db';
import { NAV_GROUPS, type NavProduct } from '@/lib/nav';
import type { Overview } from '@/lib/packs';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/onboarding.module.css';

const STEPS = ['Welcome', 'Company', 'Country', 'Industry', 'Modules', 'Team', 'Brain'] as const;
const HELLOS = ['Hello', 'Bonjour', 'Hola', 'مرحبا', 'Hallo', 'Ciao', 'こんにちは', 'Olá', 'नमस्ते', 'Merhaba'];
const FOCUS_KEY = 'getly.focus-modules';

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

type Invite = { email: string; role: string };
type LogLine = { text: string; state: 'wait' | 'ok' | 'bad' };

export default function Onboarding() {
  const router = useRouter();
  const [step, setStep] = useState(0);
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
  const [industry, setIndustry] = useState('');
  const [modules, setModules] = useState<string[]>(ALWAYS);
  const [team, setTeam] = useState<Invite[]>([{ email: '', role: 'accountant' }]);

  const [log, setLog] = useState<LogLine[]>([]);
  const [done, setDone] = useState(false);
  const [boot, setBoot] = useState(true);
  useEffect(() => { const t = setTimeout(() => setBoot(false), 1800); return () => clearTimeout(t); }, []);

  useEffect(() => {
    getSupabase().auth.getSession().then(({ data }) => {
      if (!data.session) return router.replace('/login');
      setReady(true);
      api.get('/api/invites').then(setInvites).catch(() => setInvites([]));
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

  const loadOverview = async () => {
    const d = await rpc<Overview>('accounting', 'setup_overview');
    setOverview(d);
    setCountry((v) => v || d.installed.find((p) => p.kind === 'country')?.code || '');
    setIndustry((v) => v || d.installed.find((p) => p.kind === 'industry')?.code || '');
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
      await loadOverview();
      setStep(2);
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
  };

  const toggle = (key: string) => setModules((m) => (m.includes(key) ? m.filter((k) => k !== key) : [...m, key]));

  const say = (text: string, state: LogLine['state'] = 'wait') => setLog((l) => [...l, { text, state }]);
  const settle = (state: LogLine['state']) => setLog((l) => l.map((line, i) => (i === l.length - 1 ? { ...line, state } : line)));

  const provision = async () => {
    setStep(6);
    setLog([]);
    setDone(false);
    const task = async (text: string, fn: () => Promise<unknown>) => {
      say(text);
      try { await fn(); settle('ok'); } catch (err: any) { settle('bad'); say(err.message || 'Failed', 'bad'); }
    };
    if (country) await task(`Installing ${countryName} taxes, chart of accounts and holidays`, () => rpc('accounting', 'install_country_pack', { p_country: country }));
    if (industry) await task(`Adding the ${industryName} playbook`, () => rpc('accounting', 'install_industry_pack', { p_code: industry }));
    await task(`Switching on ${modules.length} modules`, async () => {
      try { window.localStorage.setItem(FOCUS_KEY, JSON.stringify(modules)); } catch { /* preference only */ }
    });
    for (const m of team.filter((t) => t.email.trim())) {
      await task(`Inviting ${m.email}`, () => api.post('/api/team/invites', { email: m.email.trim(), role: m.role }));
    }
    await task('Waking the Brain: reading your books, people and pipeline', () => loadOverview());
    setDone(true);
  };

  const countryName = overview?.countries.find((c) => c.country === country)?.name || country;
  const industryName = overview?.industries.find((i) => i.code === industry)?.name || industry;
  const okCount = log.filter((l) => l.state === 'ok').length;

  if (!ready || boot) return (
    <div className={s.boot} aria-busy="true" aria-label="Starting Getly">
      <div className={s.logo}>G</div>
      <div className={s.bootBar}><div className={s.bootFill} /></div>
    </div>
  );

  const canNext = [true, false, Boolean(country), true, modules.length > 0, true, done][step];

  return (
    <div className={s.desk}>
      <main className={s.window} aria-labelledby="setup-title">
        <div className={s.titlebar}>
          <span className={`${s.light} ${s.red}`} /><span className={`${s.light} ${s.yellow}`} /><span className={`${s.light} ${s.green}`} />
          <div className={s.wtitle} id="setup-title">Getly Setup Assistant — {STEPS[step]}</div>
        </div>

        <div className={s.body}>
          <section className={s.pane} key={step} aria-live="polite">
            {step === 0 && (
              <>
                <p className={s.hello} lang="und">{HELLOS[hello]}</p>
                <h1 className={s.h}>Welcome to Getly</h1>
                <p className={s.sub}>One brain, one ERP. In about two minutes we will set up your company, your local taxes, the modules you need and your team, then the Brain takes over.</p>
                {invites.map((invite) => (
                  <div className={s.card} key={invite.id} style={{ marginBottom: 10 }}>
                    You've been invited to <strong>{invite.company}</strong> as {invite.role}.{' '}
                    <button className="primary" disabled={busy} onClick={() => accept(invite)}>Join {invite.company}</button>
                  </div>
                ))}
              </>
            )}

            {step === 1 && (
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

            {step === 2 && (
              <>
                <h1 className={s.h}>Where is your company based?</h1>
                <p className={s.sub}>We add the right taxes, chart of accounts, payroll rules and public holidays.</p>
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
              </>
            )}

            {step === 3 && (
              <>
                <h1 className={s.h}>What does your company do?</h1>
                <p className={s.sub}>We load an industry playbook and suggest the modules companies like yours start with.</p>
                <div className={s.grid}>
                  {(overview?.industries || []).map((i) => (
                    <button key={i.code} type="button" aria-pressed={i.code === industry}
                      className={`${s.tile} ${i.code === industry ? s.tileOn : ''}`} onClick={() => pickIndustry(i.code, i.name)}>
                      <strong>{i.name}</strong><small>{i.summary}</small>
                    </button>
                  ))}
                </div>
              </>
            )}

            {step === 4 && (
              <>
                <h1 className={s.h}>Choose your modules</h1>
                <p className={s.sub}>We picked these for {industryName || 'you'}. Everything else stays one click away in the sidebar.</p>
                <div className={s.grid}>
                  {PICKABLE.map((p) => (
                    <button key={p.key} type="button" aria-pressed={modules.includes(p.key)}
                      className={`${s.tile} ${modules.includes(p.key) ? s.tileOn : ''}`} onClick={() => toggle(p.key)}>
                      <Icon name={p.icon} size={20} /><strong>{p.name}</strong>
                    </button>
                  ))}
                </div>
              </>
            )}

            {step === 5 && (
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

            {step === 6 && (
              <>
                <div className={s.glyph}><Icon name="brain" size={28} /></div>
                <h1 className={s.h}>{done ? 'All set. Your ERP is live.' : 'Setting up your company…'}</h1>
                {!done && <p className={s.eta}>About {Math.max(1, 6 - okCount * 2)} seconds remaining</p>}
                <p className={s.sub}>{done ? 'The Brain now watches your books, people and pipeline, and will bring you ideas on Today.' : 'This takes a few seconds. Please keep this window open.'}</p>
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
              </>
            )}

            {error && <p className="error" role="alert" style={{ marginTop: 12 }}>{error}</p>}
          </section>

          <aside className={s.preview} aria-label="Your setup so far">
            <strong style={{ fontSize: 13 }}>Your Getly</strong>
            <dl className={s.card}>
              <dt>Company</dt><dd>{name || '—'}</dd>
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
          {step > 0 && step < 6 && <button type="button" className="ghost" disabled={busy} onClick={() => setStep(step - 1)}>Back</button>}
          {step === 3 && !industry && <button type="button" className="ghost" onClick={() => setStep(4)}>Skip</button>}
          {step === 1 ? (
            <button type="submit" form="company-form" className="primary" disabled={busy || !name.trim()}>{busy ? 'Creating…' : 'Continue'}</button>
          ) : step === 5 ? (
            <button type="button" className="primary" onClick={provision}>Set up my company</button>
          ) : step === 6 ? (
            <button type="button" className="primary" disabled={!done} onClick={() => { rememberCompany(tenantId); window.location.assign('/saas'); }}>Open Getly</button>
          ) : (
            <button type="button" className="primary" disabled={!canNext} onClick={() => setStep(step + 1)}>{step === 0 ? 'Get started' : 'Continue'}</button>
          )}
        </div>
      </main>
    </div>
  );
}
