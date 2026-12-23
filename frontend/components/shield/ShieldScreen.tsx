import { useCallback, useEffect, useState } from 'react';
import { FilterPills, PageHead } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { OwnerOnly, useMyRole } from '@/components/admin/RoleArea';
import ShieldCountries from '@/components/shield/ShieldCountries';
import ShieldDashboard from '@/components/shield/ShieldDashboard';
import ShieldLookup from '@/components/shield/ShieldLookup';
import ShieldPages from '@/components/shield/ShieldPages';
import ShieldRules from '@/components/shield/ShieldRules';
import ShieldSite from '@/components/shield/ShieldSite';
import { Visit } from '@/lib/shield';
import { KIND_LABEL, NewRules, Overview, Rule, RuleCheck, Scope, Settings, ruleText, shieldCall, shieldTool, stopsMe } from '@/lib/shieldScreen';
import useSubmit from '@/lib/useSubmit';

// Visitor blocking (migration 8800). The same screen for the platform (whole app) and for one company (its public pages).

type Tab = 'dashboard' | 'blocked' | 'countries' | 'allowed' | 'lookup' | 'pages' | 'site';

const LINE: Record<Scope, string> = {
  platform: 'Decide who can open ErpJoy at all. These rules cover every page, for every company.',
  company: 'Decide who can open your shop, forms, booking, chat and landing pages, and your own website.'
};

export type ShieldActions = {
  busy: boolean;
  add: (rules: NewRules) => Promise<boolean>;
  toggle: (rule: Rule) => void;
  remove: (rule: Rule) => void;
  save: (changes: Partial<Settings>, done: string) => Promise<boolean>;
};

export default function ShieldScreen({ scope }: { scope: Scope }) {
  const owner = useMyRole().role === 'owner';   // may change the settings; always true on a company's own page
  const [data, setData] = useState<Overview | null>(null);
  const [me, setMe] = useState<Visit | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<Tab>('dashboard');
  const [days, setDays] = useState(30);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await shieldCall<Overview>(scope, 'shield_overview', { p_days: days, p_ip: me?.ip || null })); setError(''); }
    catch (err: any) { setError(err.message || 'Please try again.'); }
  }, [scope, days, me]);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { shieldTool<Visit>(scope, { action: 'me' }).then(setMe).catch(() => setMe(null)); }, [scope]);

  // On the platform a rule that stops you would lock you out of this very screen, so it is refused.
  // A company's rules only cover its public pages, so there it is a question.
  const safe = useCallback(async (reason: string | null) => {
    if (!reason) return true;
    if (scope === 'platform') {
      toast.error('This would lock you out', { detail: `${reason} Add your own address to the allow list first, with no end date.` });
      return false;
    }
    return confirmDialog(`This would block you too. ${reason} You could no longer open your own public pages from here.`, { confirmLabel: 'Block anyway', danger: true });
  }, [scope]);

  // risky: the change could shut someone out, so on the platform it waits until we know who is making it
  const reasonFor = (settings: Settings, rules: RuleCheck[], risky: boolean) => {
    if (!me) return scope === 'platform' && risky && settings.enabled ? 'We couldn’t check your own connection. Reload the page and try again.' : null;
    const now = data ? stopsMe(data.settings, data.rules, me) : null;
    const next = stopsMe(settings, rules, me);
    return next && !now ? `${KIND_LABEL[next.kind]}: ${ruleText(next.kind, next.value)} matches your own connection.` : null;
  };

  const act = async (done: string, work: () => Promise<unknown>) => (await run(async () => {
    try { await work(); toast.success(done); await load(); return true; }
    catch (err: any) { toast.error('That did not work', { detail: err.message }); return false; }
  })) === true;

  if (error && !data) return <div className="stack"><Head scope={scope} /><ErrorNotice title="Visitor blocking didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><Head scope={scope} /><Skeleton height={260} /></div>;

  const { settings, rules } = data;
  const asRules = (n: NewRules, covers: boolean) => n.values.map((value) => ({
    kind: n.kind, value, active: true, expired: false, covers_you: covers, expires_at: n.days ? new Date(Date.now() + n.days * 86_400_000).toISOString() : null
  }));

  const add = async (n: NewRules) => {
    let values = n.values;
    let covers = false;
    if (n.kind === 'isp') {
      const found = await run(() => shieldTool<{ value: string; covers_you: boolean }>(scope, { action: 'network', network: n.values[0] })
        .catch((err) => { toast.error('Provider not added', { detail: err.message }); return null; }));
      if (!found) return false;
      values = [found.value];
      covers = found.covers_you;
    }
    const reason = reasonFor(settings, [...rules, ...asRules({ ...n, values }, covers)], n.kind !== 'allow');
    if (!(await safe(reason))) return false;
    return act(n.kind === 'allow' ? 'Added to the allow list' : values.length === 1 ? 'Rule added' : `${values.length} rules added`, () => shieldCall(scope, 'shield_add_rules', {
      p_kind: n.kind, p_values: values, p_redirect: n.redirect || null, p_note: n.note || null, p_days: n.days || null
    }));
  };

  const protects = (r: Rule) => r.kind === 'allow' || r.kind === 'country';
  const actions: ShieldActions = {
    busy,
    add,
    save: async (changes, done) => {
      const next = { ...settings, ...changes };
      if (!(await safe(reasonFor(next, rules, 'enabled' in changes || 'country_mode' in changes)))) return false;
      return act(done, () => shieldCall(scope, 'shield_save_settings', { p: changes }));
    },
    toggle: async (rule) => {
      const on = !rule.active || rule.expired;
      if (!(await safe(reasonFor(settings, rules.map((r) => (r.id === rule.id ? { ...r, active: on, expired: false, expires_at: r.expired ? null : r.expires_at } : r)), on || protects(rule))))) return;
      act(on ? 'Rule is on' : 'Rule is off', () => shieldCall(scope, 'shield_rule_active', { p_id: rule.id, p_active: on }));
    },
    remove: async (rule) => {
      if (!(await safe(reasonFor(settings, rules.filter((r) => r.id !== rule.id), protects(rule))))) return;
      const ok = await confirmDialog(`Remove ${ruleText(rule.kind, rule.value, rule.name)}?`, { confirmLabel: 'Remove' });
      if (ok) act('Removed', () => shieldCall(scope, 'shield_rule_delete', { p_id: rule.id }));
    }
  };

  const count = (test: (r: Rule) => boolean) => rules.filter(test).length;
  const tabs: { id: Tab; label: string; count?: number }[] = [
    { id: 'dashboard', label: 'Dashboard' },
    { id: 'blocked', label: 'Block list', count: count((r) => r.kind !== 'allow' && r.kind !== 'country') },
    { id: 'countries', label: 'Countries', count: count((r) => r.kind === 'country') },
    { id: 'allowed', label: 'Allow list', count: count((r) => r.kind === 'allow') },
    { id: 'lookup', label: 'Look up an address' },
    ...(owner ? [{ id: 'pages' as const, label: 'Block page' }] : []),
    ...(scope === 'company' ? [{ id: 'site' as const, label: 'Your own website' }] : [])
  ];

  return (
    <div className="stack">
      <Head scope={scope} />
      <section className="card row" style={{ gap: 16, justifyContent: 'space-between', flexWrap: 'wrap' }}>
        <div>
          <strong>{settings.enabled ? 'Blocking is on' : 'Blocking is off'}</strong>
          <p className="muted small" style={{ margin: 0 }}>{settings.enabled ? 'Changes take effect within about a minute.' : 'Set up your rules first. Nobody is blocked until you switch this on.'}</p>
        </div>
        <OwnerOnly><button type="button" className={`button ${settings.enabled ? 'ghost' : 'primary'}`} disabled={busy}
          onClick={() => actions.save({ enabled: !settings.enabled }, settings.enabled ? 'Blocking is off' : 'Blocking is on')}>
          {settings.enabled ? 'Switch off' : 'Switch on'}
        </button></OwnerOnly>
      </section>
      {error && <ErrorNotice title="The latest numbers didn’t load" message={error} onRetry={load} />}
      {/* Every tab stays mounted, so half-typed text is still there after looking at another one */}
      <FilterPills<Tab> label="Visitor blocking" value={tab} options={tabs} onChange={setTab} />
      <div hidden={tab !== 'dashboard'}><ShieldDashboard stats={data.stats} days={days} onDays={setDays} /></div>
      <div hidden={tab !== 'blocked'}><ShieldRules mode="block" rules={rules.filter((r) => r.kind !== 'allow' && r.kind !== 'country')} actions={actions} me={me} /></div>
      <div hidden={tab !== 'countries'}><ShieldCountries settings={settings} rules={rules.filter((r) => r.kind === 'country')} actions={actions} /></div>
      <div hidden={tab !== 'allowed'}><ShieldRules mode="allow" rules={rules.filter((r) => r.kind === 'allow')} actions={actions} me={me} /></div>
      <div hidden={tab !== 'lookup'}><ShieldLookup scope={scope} rules={rules} actions={actions} me={me} /></div>
      <div hidden={tab !== 'pages'}><ShieldPages settings={settings} actions={actions} /></div>
      {scope === 'company' && <div hidden={tab !== 'site'}><ShieldSite settings={settings} actions={actions} onNewKey={async () => {
        const ok = await confirmDialog('Make a new site key? The line already on your website stops working until you paste the new one.', { confirmLabel: 'Make new key' });
        if (ok) act('New key made', () => shieldCall(scope, 'shield_new_key'));
      }} /></div>}
    </div>
  );
}

const Head = ({ scope }: { scope: Scope }) => <PageHead title={<><NewTag />Visitor blocking</>} line={LINE[scope]} />;
