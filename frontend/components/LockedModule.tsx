import Link from 'next/link';
import { ReactNode, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { UPGRADE_HREF } from '@/components/PlanLimitNote';
import { getSupabase } from '@/lib/supabase';
import { businessModulesOn, onFreePlan, setModuleState, useModuleState, type ModuleState } from '@/lib/installedModules';
import { ALL_PRODUCTS, type NavProduct } from '@/lib/nav';

// Odoo-style free plan (migration 6826). A business module the free plan doesn't cover opens as
// a greyed, read-only preview of its real screen under a panel that says how to unlock it:
//   * room left on the plan (or a trial running) -> switch it on
//   * trial never used -> start the 15-day trial, which switches it on
//   * otherwise -> make it the free module instead of the current one, or upgrade
// Nothing is deleted when a module locks; unlocking it brings everything back.

const nameOf = (key: string) => ALL_PRODUCTS.find((p) => p.key === key)?.name || key;
const listNames = (keys: string[]) => keys.map(nameOf).join(', ');

async function setModules(tenantId: string, on: string[]): Promise<ModuleState> {
  const { data, error } = await getSupabase().schema('core').rpc('set_modules', { p_tenant: tenantId, p_on: on });
  if (error) throw error;
  return data as ModuleState;
}

export default function LockedModule({ tenantId, role, product, state, children }: {
  tenantId: string;
  role: string;
  product: NavProduct;
  state: ModuleState;
  children: ReactNode;
}) {
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const manager = role === 'owner' || role === 'admin';
  const name = product.name;
  const trial = state.trial || null;
  const trialActive = Boolean(trial?.active);
  // Only a company whose trial actually ran out is told so; one over the cap without a trial is offered one
  const ended = Boolean(trial && !trial.active) && (state.plan_locked || []).includes(product.key);
  const current = businessModulesOn(state);
  const roomLeft = state.modules_limit == null || current.length < state.modules_limit;

  const run = async (fn: () => Promise<ModuleState>) => {
    setBusy(true);
    setError('');
    try { setModuleState(tenantId, await fn()); } catch (e: any) { setError(e?.message || 'That didn’t work. Please try again.'); }
    setBusy(false);
  };

  const switchOn = () => run(() => setModules(tenantId, [...state.modules, product.key]));

  const startTrial = () => run(async () => {
    const { data, error: e } = await getSupabase().schema('public').rpc('start_trial', { p_tenant: tenantId });
    if (e) throw e;
    const after = data as ModuleState;
    return setModules(tenantId, [...after.modules, product.key]);
  });

  const swap = async () => {
    const ok = await confirmDialog(
      `Make ${name} your free module? ${listNames(current)} will lock. Nothing is deleted, and upgrading unlocks everything again.`,
      { confirmLabel: `Use ${name}` }
    );
    if (!ok) return;
    await run(() => setModules(tenantId, [...state.modules.filter((k) => !current.includes(k)), product.key]));
  };

  const title = ended ? `${name} is locked: your free trial has ended`
    : trialActive ? `${name} is included in your free trial`
    : `${name} is locked on the free plan`;

  const line = !manager ? `Ask an owner or admin of your company to unlock ${name}.`
    : ended ? `Everything you entered in ${name} is kept. Upgrade to unlock it${current.length ? `, or make it your free module instead of ${listNames(current)}` : ''}.`
    : trialActive ? `${trial!.days_left} day${trial!.days_left === 1 ? '' : 's'} left in your trial. Switch ${name} on to use it now.`
    : roomLeft ? `Your free plan has room for one more business module. Switch ${name} on to use it.`
    : !trial ? `The free plan includes ${state.modules_limit ?? 1} business module${state.modules_limit === 1 ? '' : 's'}${current.length ? ` (${listNames(current)})` : ''}. Try every module free for 15 days, no card needed.`
    : `You’ve used your free trial. Upgrade to unlock ${name}, or make it your free module instead of ${listNames(current)}.`;

  const actions: { label: string; onClick?: () => void; href?: string; primary?: boolean }[] = [];
  if (manager) {
    if (trialActive || roomLeft) actions.push({ label: busy ? 'Switching on…' : `Switch on ${name}`, onClick: switchOn, primary: true });
    else if (!trial) actions.push({ label: busy ? 'Starting your trial…' : 'Start 15-day free trial', onClick: startTrial, primary: true });
    if (!trialActive && !roomLeft && current.length) actions.push({ label: `Make ${name} my free module`, onClick: swap });
    actions.push({ label: 'Upgrade', href: UPGRADE_HREF, primary: !actions.some((a) => a.primary) });
  }

  return (
    <div className="locked-module">
      <section className="locked-panel" role="region" aria-label={`${name} is locked`}>
        <div className="locked-icon" aria-hidden="true"><Icon name="lock" size={22} /></div>
        <div className="locked-text">
          <h2>{title}</h2>
          <p className="muted">{line}</p>
          {error && <ErrorNotice message={error} />}
          <div className="locked-actions">
            {actions.map((a) => a.href
              ? <a key={a.label} className={`button ${a.primary ? 'primary' : 'ghost'} always`} href={a.href}>{a.label}</a>
              : <button key={a.label} type="button" className={`button ${a.primary ? 'primary' : 'ghost'} always`} disabled={busy} onClick={a.onClick}>{a.label}</button>)}
            {!manager && <Link className="button ghost always" href="/dashboard/today">Back to Today</Link>}
          </div>
        </div>
      </section>
      <p className="locked-caption muted">Preview of {name}: what you’ll get when it’s unlocked.</p>
      <div className="locked-preview" inert aria-hidden="true">{children}</div>
    </div>
  );
}

// Thin bar on every page of a free company that is on a trial, or whose trial ended with modules locked
export function TrialBanner({ tenantId }: { tenantId: string }) {
  const state = useModuleState(tenantId);
  if (!state || !onFreePlan(state) || !state.trial) return null;
  const locked = state.plan_locked || [];
  if (state.trial.active) {
    const days = state.trial.days_left;
    return (
      <div className="trial-bar" role="status">
        <Icon name="clock" size={16} />
        <span><strong>Free trial:</strong> {days} day{days === 1 ? '' : 's'} left. Every module is unlocked until then.</span>
        <a className="button small primary always" href={UPGRADE_HREF}>Upgrade</a>
      </div>
    );
  }
  if (!locked.length) return null;
  return (
    <div className="trial-bar ended" role="status">
      <Icon name="lock" size={16} />
      <span><strong>Your free trial has ended.</strong> {listNames(locked)} {locked.length === 1 ? 'is' : 'are'} locked; your data is kept.</span>
      <Link className="button small ghost always" href="/dashboard/setup/modules">Choose your free module</Link>
      <a className="button small primary always" href={UPGRADE_HREF}>Upgrade</a>
    </div>
  );
}
