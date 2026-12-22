import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import MarketingNav from '@/components/MarketingNav';
import PortalLogo from '@/components/portal/PortalLogo';
import Icon from '@/components/Icon';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import { PORTAL_TABS, customerTabs, lookStyle } from '@/lib/portalLook';
import c from '@/styles/companyLinks.module.css';

// Portal look and welcome (migrations 8280 and 8990): colour, logo, text size and menu, used by pages/portal/home.tsx;
// and welcome rules that show different customers a different message, with a preview that says which rule matched and why.

type Settings = { saved: boolean; brand_color: string; logo_url: string | null; welcome: string; menu: string[]; big_buttons: boolean; font_px: number };
type Rule = { id: string; name: string; match_kind: Kind; match_value: string | null; message: string;
  article_id: string | null; article: string | null; priority: number; active: boolean };
type Kind = 'everyone' | 'group' | 'new_customer' | 'owes_money';
type Preview = { message: string; article?: string | null; why: string };

const KIND_LABEL: Record<Kind, string> = {
  everyone: 'Everyone', group: 'Customers in a group', new_customer: 'New customers (under 30 days)', owes_money: 'Customers who owe money'
};
const BLANK_RULE = { name: '', kind: 'everyone' as Kind, value: '', message: '', priority: 100 };

export default function PortalLook() {
  return <AppShell><Look /></AppShell>;
}

function Look() {
  const [s, setS] = useState<Settings | null>(null);
  const [savedWelcome, setSavedWelcome] = useState('');
  const [rules, setRules] = useState<Rule[]>([]);
  const account = useAccount();
  const [error, setError] = useState('');
  const [rule, setRule] = useState(BLANK_RULE);
  const [test, setTest] = useState({ group: '', days: 365, owes: false });
  const [preview, setPreview] = useState<Preview | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [st, rl] = await Promise.all([rpc<Settings>('crm', 'cp_settings_get'), rpc<Rule[]>('crm', 'cp_rules_list')]);
      setS(st); setSavedWelcome(st.welcome); setRules(rl); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  // Only the rules, so changes to the look that aren't saved yet stay on the form
  const loadRules = () => rpc<Rule[]>('crm', 'cp_rules_list').then(setRules, (err) => toast.error('Couldn’t refresh the rules', { detail: err.message }));

  const head = (
    <div className="page-head"><div>
      <h1>Portal look</h1>
      <p className="muted">Make the customer portal look like your business, choose its menu, and greet different customers in different ways.</p>
    </div></div>
  );
  if (error) return <div className="stack"><MarketingNav />{head}<ErrorNotice title="Portal settings didn’t load" message={error} onRetry={load} /></div>;
  if (!s) return <div className="stack"><MarketingNav />{head}<SkeletonText lines={8} /></div>;

  const save = () => run(async () => {
    // The welcome is sent only if it was changed here: it can also be changed in Customer portal
    const { welcome, ...look } = s;
    try { await rpc('crm', 'cp_settings_save', { p: welcome === savedWelcome ? look : s }); toast.success('Portal look saved'); load(); }
    catch (err: any) { toast.error('Couldn’t save the portal look', { detail: err.message }); }
  });

  const addRule = () => {
    if (rule.name.trim().length < 2 || rule.message.trim().length < 2) { toast.error('Give the rule a name and a message'); return; }
    run(async () => {
      try {
        await rpc('crm', 'cp_rule_save', { p_id: null, p_name: rule.name, p_kind: rule.kind, p_value: rule.value || null,
          p_message: rule.message, p_article: null, p_priority: rule.priority, p_active: true });
        toast.success('Welcome rule added'); setRule(BLANK_RULE); loadRules();
      } catch (err: any) { toast.error('Couldn’t add the rule', { detail: err.message }); }
    });
  };

  const toggle = (r: Rule) => run(async () => {
    try {
      await rpc('crm', 'cp_rule_save', { p_id: r.id, p_name: r.name, p_kind: r.match_kind, p_value: r.match_value,
        p_message: r.message, p_article: r.article_id, p_priority: r.priority, p_active: !r.active });
      loadRules();
    } catch (err: any) { toast.error('Couldn’t change the rule', { detail: err.message }); }
  });

  const del = async (r: Rule) => {
    if (!(await confirmDialog(`Delete the rule “${r.name}”?`))) return;
    run(async () => {
      try { await rpc('crm', 'cp_rule_delete', { p_id: r.id }); toast.success('Rule deleted'); loadRules(); }
      catch (err: any) { toast.error('Couldn’t delete the rule', { detail: err.message }); }
    });
  };

  const tryIt = () => run(async () => {
    try { setPreview(await rpc<Preview>('crm', 'cp_welcome_preview', { p_group: test.group, p_days_customer: test.days, p_owes: test.owes })); }
    catch (err: any) { toast.error('Couldn’t preview', { detail: err.message }); }
  });

  const set = <K extends keyof Settings>(k: K, v: Settings[K]) => setS({ ...s, [k]: v });
  const moveTab = (at: number, by: number) => {
    const menu = [...s.menu];
    [menu[at], menu[at + by]] = [menu[at + by], menu[at]];
    set('menu', menu);
  };
  const checks = [
    !s.big_buttons && 'small buttons are hard to hit with a thumb.',
    s.font_px < 14 && 'text under 14px is hard to read.'
  ].filter((x): x is string => !!x);

  return (
    <div className="stack">
      <MarketingNav />
      {head}
      <section className="card stack">
        <h2>Look</h2>
        {!s.saved && <p className="notice">Nothing is saved yet, so the portal has the standard look. Save to use yours.</p>}
        <label>Main colour <input type="color" value={s.brand_color} onChange={(e) => set('brand_color', e.target.value)} /></label>
        <label>Logo web address (https)<input value={s.logo_url || ''} maxLength={500} onChange={(e) => set('logo_url', e.target.value || null)} /></label>
        <label>Standard welcome<input value={s.welcome} maxLength={500} onChange={(e) => set('welcome', e.target.value)} />
          <span className="muted small">The same note as in Customer portal. Suppliers see it too.</span></label>
        <label>Text size (px)<input type="number" min={12} max={24} value={s.font_px} onChange={(e) => set('font_px', Math.round(Number(e.target.value)))} /></label>
        <label className="row" style={{ gap: 8 }}>
          <input type="checkbox" checked={s.big_buttons} onChange={(e) => set('big_buttons', e.target.checked)} />Big, thumb-sized buttons
        </label>
        <div role="group" aria-labelledby="menu-title">
          <h3 id="menu-title">Customer menu</h3>
          <p className="muted small">Overview always comes first. Leaving a tab out hides it from the menu; it doesn’t lock the records. Without Questions or Feedback, customers can’t send any.</p>
          <ul className={c.tabs}>
            {[...s.menu, ...PORTAL_TABS.filter((t) => !s.menu.includes(t))].map((t) => {
              const at = s.menu.indexOf(t);
              return (
                <li key={t}>
                  <label className="row" style={{ gap: 8 }}><input type="checkbox" checked={at >= 0} onChange={() => set('menu', at >= 0 ? s.menu.filter((x) => x !== t) : [...s.menu, t])} />{t}</label>
                  {at >= 0 && <>
                    <button type="button" className="ghost small" disabled={at === 0} aria-label={`Move ${t} up`} onClick={() => moveTab(at, -1)}><Icon name="chevron-down" size={14} className={c.up} /></button>
                    <button type="button" className="ghost small" disabled={at === s.menu.length - 1} aria-label={`Move ${t} down`} onClick={() => moveTab(at, 1)}><Icon name="chevron-down" size={14} /></button>
                  </>}
                </li>
              );
            })}
          </ul>
        </div>
        <div className={c.preview} style={lookStyle(s)} aria-label="Preview">
          <div className={c.previewBar}><PortalLogo url={s.logo_url} company={account?.me.tenant.name || ''} /><strong>{account?.me.tenant.name}</strong></div>
          <div>{s.welcome || 'Your invoices, statement and payments.'}</div>
          <div className={c.previewTabs}>{customerTabs(s.menu).map((t) => <span key={t}>{t}</span>)}</div>
        </div>
        {checks.length > 0 && <ul>{checks.map((why) => <li key={why} className="small">On phones: {why}</li>)}</ul>}
        {account?.isManager && <div><button className="primary" disabled={busy} onClick={save}>Save look</button></div>}
      </section>

      <section className="card stack">
        <h2>Welcome rules</h2>
        <p className="muted small">Each customer sees the message of the first active rule that matches, lowest priority number first. If none match, the standard welcome shows. Group names must match a customer group exactly.</p>
        {rules.length === 0 ? <EmptyState compact icon="waving_hand" title="No welcome rules yet" line="Add one below, for example a thank-you for new customers." />
          : (
            <div className="table-wrap"><table>
              <thead><tr><th>Priority</th><th>Name</th><th>Who</th><th>Message</th><th>On</th><th /></tr></thead>
              <tbody>
                {rules.map((r) => (
                  <tr key={r.id}>
                    <td>{r.priority}</td><td>{r.name}</td>
                    <td>{KIND_LABEL[r.match_kind]}{r.match_value ? `: ${r.match_value}` : ''}</td>
                    <td>{r.message}</td><td>{r.active ? 'Yes' : 'No'}</td>
                    <td className="row" style={{ gap: 6 }}>
                      <button className="small" disabled={busy} onClick={() => toggle(r)}>{r.active ? 'Turn off' : 'Turn on'}</button>
                      <button className="small" disabled={busy} onClick={() => del(r)}>Delete</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table></div>
          )}
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <input placeholder="Rule name" maxLength={120} value={rule.name} onChange={(e) => setRule({ ...rule, name: e.target.value })} />
          <select value={rule.kind} onChange={(e) => setRule({ ...rule, kind: e.target.value as Kind })}>
            {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
          </select>
          {rule.kind === 'group' && <input placeholder="Group name" maxLength={120} value={rule.value} onChange={(e) => setRule({ ...rule, value: e.target.value })} />}
          <input style={{ flex: 1, minWidth: 220 }} placeholder="Message they see" maxLength={500} value={rule.message} onChange={(e) => setRule({ ...rule, message: e.target.value })} />
          <input type="number" min={1} max={1000} style={{ width: 90 }} title="Priority" value={rule.priority} onChange={(e) => setRule({ ...rule, priority: Number(e.target.value) })} />
          <button disabled={busy} onClick={addRule}>Add rule</button>
        </div>
      </section>

      <section className="card stack">
        <h2>Try it: what would this customer see?</h2>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Customer group<input value={test.group} onChange={(e) => setTest({ ...test, group: e.target.value })} /></label>
          <label>Customer for (days)<input type="number" min={0} value={test.days} onChange={(e) => setTest({ ...test, days: Number(e.target.value) })} /></label>
          <label className="row" style={{ gap: 6 }}><input type="checkbox" checked={test.owes} onChange={(e) => setTest({ ...test, owes: e.target.checked })} />Owes money</label>
          <button disabled={busy} onClick={tryIt}>Show me</button>
        </div>
        {preview && (
          <div className="card">
            <strong>{preview.message || 'Your invoices, statement and payments.'}</strong>
            {preview.article && <div className="small">Suggested article: {preview.article}</div>}
            <div className="muted small">Why? {preview.why}</div>
          </div>
        )}
      </section>
    </div>
  );
}
