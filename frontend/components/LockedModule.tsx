import Link from 'next/link';
import { FormEvent, ReactNode, useState } from 'react';
import ContactFields from '@/components/ContactFields';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { UPGRADE_HREF } from '@/components/PlanLimitNote';
import { getSupabase } from '@/lib/supabase';
import { onFreePlan, setModuleState, useModuleState, type ModuleState } from '@/lib/installedModules';
import { TRIAL_DAYS, byChannel, canReach, requestModules, startTrial, type Contact } from '@/lib/moduleTrial';
import { ALL_PRODUCTS, type NavProduct } from '@/lib/nav';

// Free plan (migration 8780). A business module the plan doesn't cover opens as a greyed, read-only
// preview of its real screen under a panel that says how to unlock it:
//   * on the plan or on trial, just switched off -> switch it on
//   * a trial pick left -> try it free for 15 days
//   * otherwise -> ask ErpJoy for a trial (a lead on ErpJoy's CRM), or upgrade
// Nothing is deleted when a module locks; unlocking it brings everything back.

const nameOf = (key: string) => ALL_PRODUCTS.find((p) => p.key === key)?.name || key;
const listNames = (keys: string[]) => keys.map(nameOf).join(', ');
const days = (n: number) => `${n} day${n === 1 ? '' : 's'}`;

export default function LockedModule({ tenantId, role, product, state, children }: {
  tenantId: string;
  role: string;
  product: NavProduct;
  state: ModuleState;
  children: ReactNode;
}) {
  const saved = state.contact || null;
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState(!saved);
  const [contact, setContact] = useState<Contact>({ channel: saved?.channel || 'whatsapp', phone: saved?.phone || '' });
  const manager = role === 'owner' || role === 'admin';
  const { key, name } = product;
  const allowed = (state.allowed || []).includes(key);
  const picksLeft = state.trial_picks_left || 0;
  // A second pick ends on the same day as the first
  const tryDays = picksLeft > 0 && state.trial?.active ? state.trial.days_left : TRIAL_DAYS;
  const ended = (state.trial_modules || []).some((m) => m.key === key && !m.active);
  const requested = (state.requested || []).includes(key);
  const asking = manager && !allowed && !requested && picksLeft === 0;

  const run = async (fn: () => Promise<ModuleState>) => {
    setBusy(true);
    setError('');
    try { setModuleState(tenantId, await fn()); } catch (e: any) { setError(e?.message || 'That didn’t work. Please try again.'); }
    setBusy(false);
  };

  const switchOn = () => run(async () => {
    const { data, error: e } = await getSupabase().schema('core').rpc('set_modules', { p_tenant: tenantId, p_on: [...state.modules, key] });
    if (e) throw e;
    return data as ModuleState;
  });
  const ask = (event: FormEvent) => {
    event.preventDefault();
    run(() => requestModules(tenantId, [key], editing ? contact : undefined));
  };

  const title = allowed ? `${name} is switched off`
    : requested ? `We’ve got your request for ${name}`
    : ended ? `${name} is locked: your free trial has ended`
    : `${name} is locked on the free plan`;

  const line = !manager ? `Ask an owner or admin of your company to unlock ${name}.`
    : allowed ? `${name} is included for you. Switch it on to use it.`
    : requested ? `We’ll contact you ${byChannel(saved?.channel)} to set up your trial. Don’t want to wait? Upgrade to unlock every module.`
    : picksLeft > 0 ? `Try ${name} free for ${days(tryDays)}, no card needed. You can choose ${picksLeft} module${picksLeft === 1 ? '' : 's'} to try, and a choice can’t be swapped later.`
    : `${ended ? `Everything you entered in ${name} is kept. ` : ''}Ask us for a free trial of ${name} and we’ll contact you to set it up, or upgrade to unlock every module.`;

  return (
    <div className="locked-module">
      <section className="locked-panel" role="region" aria-label={`${name} is locked`}>
        <div className="locked-icon" aria-hidden="true"><Icon name="lock" size={22} /></div>
        <div className="locked-text">
          <h2>{title}</h2>
          <p className="muted">{line}</p>
          {error && <ErrorNotice message={error} />}
          <form className="locked-ask" onSubmit={ask}>
            {asking && (editing
              ? <ContactFields value={contact} onChange={setContact} disabled={busy} />
              : <p>We’ll contact you {byChannel(saved?.channel)}{saved?.channel !== 'email' && saved?.phone ? ` at ${saved.phone}` : ''}. <button type="button" className="link" onClick={() => setEditing(true)}>Change</button></p>)}
            <div className="locked-actions">
              {manager && allowed && <button type="button" className="button primary always" disabled={busy} onClick={switchOn}>{busy ? 'Switching on…' : `Switch on ${name}`}</button>}
              {manager && !allowed && !requested && picksLeft > 0 && (
                <button type="button" className="button primary always" disabled={busy} onClick={() => run(() => startTrial(tenantId, [key]))}>{busy ? 'Starting…' : `Try ${name} free for ${days(tryDays)}`}</button>
              )}
              {asking && <button type="submit" className="button primary always" disabled={busy || (editing && !canReach(contact))}>{busy ? 'Sending…' : `Ask for a trial of ${name}`}</button>}
              {manager && !allowed && <a className={`button ${requested ? 'primary' : 'ghost'} always`} href={UPGRADE_HREF}>Upgrade</a>}
              {!manager && <Link className="button ghost always" href="/dashboard/today">Back to Today</Link>}
            </div>
          </form>
        </div>
      </section>
      <p className="locked-caption muted">Preview of {name}: what you’ll get when it’s unlocked.</p>
      <div className="locked-preview" inert aria-hidden="true">{children}</div>
    </div>
  );
}

// Thin bar on every page of a free company with modules on trial, or whose trial ended with modules locked
export function TrialBanner({ tenantId }: { tenantId: string }) {
  const state = useModuleState(tenantId);
  if (!state || !onFreePlan(state)) return null;
  const mods = state.trial_modules || [];
  const active = mods.filter((m) => m.active);
  const ended = mods.filter((m) => !m.active).map((m) => m.key);
  if (active.length) {
    return (
      <div className="trial-bar" role="status">
        <Icon name="clock" size={16} />
        <span><strong>Free trial:</strong> {active.map((m) => `${nameOf(m.key)}, ${days(m.days_left)} left`).join('; ')}. {listNames(state.free_modules || [])} stays free.</span>
        <a className="button small primary always" href={UPGRADE_HREF}>Upgrade</a>
      </div>
    );
  }
  if (!ended.length) return null;
  return (
    <div className="trial-bar ended" role="status">
      <Icon name="lock" size={16} />
      <span><strong>Your free trial has ended.</strong> {listNames(ended)} {ended.length === 1 ? 'is' : 'are'} locked; your data is kept. {listNames(state.free_modules || [])} stays free.</span>
      <a className="button small primary always" href={UPGRADE_HREF}>Upgrade</a>
    </div>
  );
}
