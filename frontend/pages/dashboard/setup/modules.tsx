import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { UPGRADE_HREF } from '@/components/PlanLimitNote';
import { toast } from '@/components/Toast';
import { SkeletonTable } from '@/components/Skeleton';
import { BASICS, loadModules, onFreePlan, setModuleState, useModuleState, type ModuleState } from '@/lib/installedModules';
import { MODULES } from '@/lib/modules';
import { switchModule } from '@/lib/moduleSwitch';
import { TRIAL_DAYS } from '@/lib/moduleTrial';
import { NAV_ADMIN, NAV_FOOT, NAV_GROUPS, type NavProduct } from '@/lib/nav';
import { getSupabase } from '@/lib/supabase';

// Which modules the company uses. Switched-off modules leave the menu and search for everyone and
// their pages say they are off. Nothing is deleted: switching a module back on brings everything back.

export default function ModulesPage() {
  return <AppShell><Modules /></AppShell>;
}

const GROUPS: { label: string; items: NavProduct[] }[] = [
  ...NAV_GROUPS.map((g) => ({ label: g.label || 'Start', items: g.items.filter((p) => !p.alias) })),
  { label: 'Admin', items: [...NAV_ADMIN, ...NAV_FOOT] }
];

const same = (a: string[], b: string[]) => a.length === b.length && a.every((k) => b.includes(k));

function Modules() {
  const account = useAccount();
  const tenant = account?.tenantId || '';
  const manager = !!account?.isManager;
  const state = useModuleState(tenant);
  const [draft, setDraft] = useState<string[] | null>(null);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  useEffect(() => { if (tenant) loadModules(tenant).catch(() => { /* the hook shows the failure */ }); }, [tenant]);
  useEffect(() => { if (state && draft === null) setDraft(state.modules); }, [state, draft]);

  const known = useMemo(() => new Set(state ? [...state.modules, ...state.hidden] : []), [state]);
  const groups = useMemo(() => GROUPS.map((g) => ({ ...g, items: g.items.filter((p) => known.has(p.key)) })).filter((g) => g.items.length), [known]);

  if (!state || !draft) {
    return <div className="stack">{state === null && tenant ? <ErrorNotice message="Your modules could not be loaded." onRetry={() => loadModules(tenant)} /> : <SkeletonTable rows={8} columns={3} />}</div>;
  }

  const locked = new Set(state.locked);
  const recommended = new Set(state.recommended || []);
  const changed = !same(draft, state.modules);
  const doesOf = (key: string) => MODULES.find((m) => m.key === key)?.does;
  // Free plan: anything outside the basics, CRM and the modules on trial opens as a locked preview instead of a switch
  const free = onFreePlan(state) && Array.isArray(state.allowed);
  const usable = new Set([...(state.plan_free || BASICS), ...locked, ...(state.allowed || [])]);
  const planLocked = (key: string) => free && !usable.has(key);
  const alwaysOn = (key: string) => locked.has(key) || (free && (state.free_modules || []).includes(key));
  const picksLeft = state.trial_picks_left || 0;
  const tryDays = state.trial?.active ? state.trial.days_left : TRIAL_DAYS; // a second pick ends with the first

  const toggle = async (key: string) => {
    if (alwaysOn(key) || planLocked(key)) return;
    setDraft(await switchModule(key, draft));
  };

  const save = async (on: string[]) => {
    setBusy(true);
    setError('');
    const { data, error: e } = await getSupabase().schema('core').rpc('set_modules', { p_tenant: tenant, p_on: on });
    setBusy(false);
    if (e) { setError(e.message); return; }
    const next = data as ModuleState;
    setModuleState(tenant, next);
    setDraft(next.modules);
    toast.success('Modules saved', { detail: 'The menu now shows only the modules that are on.' });
  };

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Modules</h1>
          <p className="muted">Choose what your company uses. Modules you switch off leave the menu and search for everyone. Nothing is deleted, and switching a module back on brings it all back.</p>
        </div>
        <div className="actions"><Link href="/dashboard/setup/packs" className="button">Industry packs</Link></div>
      </div>

      {error && <ErrorNotice message={error} />}
      {free && (
        <p className="notice" role="status">
          <strong>Free plan:</strong> CRM is free for good.{' '}
          {picksLeft > 0 ? `Choose ${picksLeft} more module${picksLeft === 1 ? '' : 's'} to try free for ${tryDays} day${tryDays === 1 ? '' : 's'}.` : 'You’ve chosen your trial modules.'}{' '}
          Open any locked module to see it and {picksLeft > 0 ? 'try it' : 'ask us for a trial'}. <a href={UPGRADE_HREF}>Upgrade</a> to use them all.
        </p>
      )}

      {state.mode === 'all' && (
        <section className="card">
          <h2>Your company sees every module</h2>
          <p className="muted">Install an industry pack to get a recommended set for your trade, or switch off what you don&apos;t use below.</p>
        </section>
      )}

      {state.recommended && (
        <section className="card">
          <h2>Recommended for your industry</h2>
          <p className="muted">{state.recommended.length} modules from the {state.pack?.replace(/_/g, ' ')} pack, including the basics every company gets.</p>
          {manager && (
            <div className="actions">
              <button type="button" className="button" disabled={busy || same(draft, state.recommended)} onClick={() => setDraft((state.recommended || draft).filter((k) => !planLocked(k)))}>Use the recommendation</button>
            </div>
          )}
        </section>
      )}

      {!manager && <p className="muted">Only owners and admins can change modules.</p>}

      {groups.map((g) => (
        <section key={g.label} className="card">
          <h2>{g.label}</h2>
          <div className="module-picker">
            {g.items.map((p) => {
              const on = draft.includes(p.key);
              if (planLocked(p.key)) {
                return (
                  <Link key={p.key} className="module-locked" href={p.path} title={doesOf(p.key)}>
                    <Icon name="lock" size={14} />{p.name}
                    <span className="badge">{(state.requested || []).includes(p.key) ? 'Requested' : picksLeft > 0 ? 'Try free' : 'Ask for a trial'}</span>
                  </Link>
                );
              }
              const hint = alwaysOn(p.key) ? 'Always on' : recommended.has(p.key) && !BASICS.has(p.key) ? 'Recommended' : '';
              return (
                <label key={p.key} className={on ? 'is-on' : ''} title={doesOf(p.key)}>
                  <input type="checkbox" role="switch" checked={on} disabled={!manager || busy || alwaysOn(p.key)} onChange={() => toggle(p.key)} />
                  {p.name}
                  {hint && <span className="badge">{hint}</span>}
                </label>
              );
            })}
          </div>
        </section>
      ))}

      {manager && (
        <div className="actions sticky-actions">
          <button type="button" className="button primary" disabled={busy || !changed} onClick={() => save(draft)}>{busy ? 'Saving…' : `Save (${draft.length} on)`}</button>
          <button type="button" className="button ghost" disabled={busy || !changed} onClick={() => setDraft(state.modules)}>Undo changes</button>
        </div>
      )}
    </div>
  );
}
