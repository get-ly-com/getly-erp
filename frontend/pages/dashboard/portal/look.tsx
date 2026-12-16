import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import PortalNav from '@/components/PortalNav';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';

// Portal look and welcome (migration 8280): colours, logo, menu and sections; a phone-readiness check with the
// reason for each result; and welcome rules that show different customers a different message, with a preview
// that says which rule matched and why.

type Settings = { brand_color: string; logo_url: string | null; logo_kb: number | null; welcome: string; menu: string[];
  show_kb: boolean; show_community: boolean; show_feedback: boolean; phone_layout: boolean; big_buttons: boolean; font_px: number };
type Rule = { id: string; name: string; match_kind: Kind; match_value: string | null; message: string;
  article_id: string | null; article: string | null; priority: number; active: boolean };
type Report = { phone_checks: { check: string; ok: boolean; why: string }[] };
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
  const [menuText, setMenuText] = useState('');
  const [rules, setRules] = useState<Rule[]>([]);
  const [checks, setChecks] = useState<Report['phone_checks']>([]);
  const [error, setError] = useState('');
  const [rule, setRule] = useState(BLANK_RULE);
  const [test, setTest] = useState({ group: '', days: 365, owes: false });
  const [preview, setPreview] = useState<Preview | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [st, rl, rp] = await Promise.all([
        rpc<Settings>('crm', 'cp_settings_get'), rpc<Rule[]>('crm', 'cp_rules_list'), rpc<Report>('crm', 'cp_report', { p_days: 30 })
      ]);
      setS(st); setMenuText(st.menu.join(', ')); setRules(rl); setChecks(rp.phone_checks); setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head"><div>
      <h1>Look and welcome</h1>
      <p className="muted">Make the portal look like your business, check it works well on phones, and greet different customers in different ways.</p>
    </div></div>
  );
  if (error) return <div className="stack"><PortalNav />{head}<ErrorNotice title="Portal settings didn’t load" message={error} onRetry={load} /></div>;
  if (!s) return <div className="stack"><PortalNav />{head}<SkeletonText lines={8} /></div>;

  const save = () => run(async () => {
    const menu = menuText.split(',').map((x) => x.trim()).filter(Boolean);
    try { await rpc('crm', 'cp_settings_save', { p: { ...s, menu } }); toast.success('Portal look saved'); load(); }
    catch (err: any) { toast.error('Couldn’t save the portal look', { detail: err.message }); }
  });

  const addRule = () => {
    if (rule.name.trim().length < 2 || rule.message.trim().length < 2) { toast.error('Give the rule a name and a message'); return; }
    run(async () => {
      try {
        await rpc('crm', 'cp_rule_save', { p_id: null, p_name: rule.name, p_kind: rule.kind, p_value: rule.value || null,
          p_message: rule.message, p_article: null, p_priority: rule.priority, p_active: true });
        toast.success('Welcome rule added'); setRule(BLANK_RULE); load();
      } catch (err: any) { toast.error('Couldn’t add the rule', { detail: err.message }); }
    });
  };

  const toggle = (r: Rule) => run(async () => {
    try {
      await rpc('crm', 'cp_rule_save', { p_id: r.id, p_name: r.name, p_kind: r.match_kind, p_value: r.match_value,
        p_message: r.message, p_article: r.article_id, p_priority: r.priority, p_active: !r.active });
      load();
    } catch (err: any) { toast.error('Couldn’t change the rule', { detail: err.message }); }
  });

  const del = (r: Rule) => {
    if (!window.confirm(`Delete the rule "${r.name}"?`)) return;
    run(async () => {
      try { await rpc('crm', 'cp_rule_delete', { p_id: r.id }); toast.success('Rule deleted'); load(); }
      catch (err: any) { toast.error('Couldn’t delete the rule', { detail: err.message }); }
    });
  };

  const tryIt = () => run(async () => {
    try { setPreview(await rpc<Preview>('crm', 'cp_welcome_preview', { p_group: test.group, p_days_customer: test.days, p_owes: test.owes })); }
    catch (err: any) { toast.error('Couldn’t preview', { detail: err.message }); }
  });

  const set = <K extends keyof Settings>(k: K, v: Settings[K]) => setS({ ...s, [k]: v });
  const passing = checks.filter((c) => c.ok).length;

  return (
    <div className="stack">
      <PortalNav />
      {head}
      <section className="card stack">
        <h2>Look</h2>
        <label>Main colour <input type="color" value={s.brand_color} onChange={(e) => set('brand_color', e.target.value)} /></label>
        <label>Logo web address (https)<input value={s.logo_url || ''} maxLength={500} onChange={(e) => set('logo_url', e.target.value || null)} /></label>
        <label>Logo size in KB<input type="number" min={0} value={s.logo_kb ?? ''} onChange={(e) => set('logo_kb', e.target.value === '' ? null : Number(e.target.value))} /></label>
        <label>Standard welcome<input value={s.welcome} maxLength={300} onChange={(e) => set('welcome', e.target.value)} /></label>
        <label>Menu items, separated by commas<input value={menuText} onChange={(e) => setMenuText(e.target.value)} /></label>
        <label>Text size (px)<input type="number" min={12} max={24} value={s.font_px} onChange={(e) => set('font_px', Number(e.target.value))} /></label>
        {([['show_kb', 'Show help articles'], ['show_community', 'Show customer questions'], ['show_feedback', 'Ask for feedback'],
           ['phone_layout', 'Use the phone layout on small screens'], ['big_buttons', 'Big, thumb-sized buttons']] as [keyof Settings, string][]).map(([k, label]) => (
          <label key={k} className="row" style={{ gap: 8 }}>
            <input type="checkbox" checked={Boolean(s[k])} onChange={(e) => set(k, e.target.checked as never)} />{label}
          </label>
        ))}
        <div className="card" style={{ borderTop: `4px solid ${s.brand_color}`, fontSize: s.font_px }}>
          <div className="muted small">Preview</div><strong>{s.welcome}</strong>
          <div className="row" style={{ gap: 8, flexWrap: 'wrap', marginTop: 8 }}>{menuText.split(',').filter((x) => x.trim()).map((m) => <span key={m} className="badge">{m.trim()}</span>)}</div>
        </div>
        <div><button className="btn primary" disabled={busy} onClick={save}>Save look</button></div>
      </section>

      <section className="card stack">
        <h2>Ready for phones: {passing} of {checks.length} checks pass</h2>
        <p className="muted small">Based on the saved settings. Save first to re-check.</p>
        <ul>
          {checks.map((c) => (
            <li key={c.check}><strong className={c.ok ? '' : 'text-danger'}>{c.ok ? 'Pass' : 'Fix'}</strong> {c.check} <span className="muted small">Why? {c.why}</span></li>
          ))}
        </ul>
      </section>

      <section className="card stack">
        <h2>Welcome rules</h2>
        <p className="muted small">Each customer sees the message of the first active rule that matches, lowest priority number first. If none match, the standard welcome shows.</p>
        {rules.length === 0 ? <EmptyState compact icon="waving_hand" title="No welcome rules yet" line="Add one below, for example a thank-you for new customers." />
          : (
            <table className="table">
              <thead><tr><th>Priority</th><th>Name</th><th>Who</th><th>Message</th><th>On</th><th /></tr></thead>
              <tbody>
                {rules.map((r) => (
                  <tr key={r.id}>
                    <td>{r.priority}</td><td>{r.name}</td>
                    <td>{KIND_LABEL[r.match_kind]}{r.match_value ? `: ${r.match_value}` : ''}</td>
                    <td>{r.message}</td><td>{r.active ? 'Yes' : 'No'}</td>
                    <td className="row" style={{ gap: 6 }}>
                      <button className="btn small" disabled={busy} onClick={() => toggle(r)}>{r.active ? 'Turn off' : 'Turn on'}</button>
                      <button className="btn small" disabled={busy} onClick={() => del(r)}>Delete</button>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        <div className="row" style={{ gap: 8, flexWrap: 'wrap' }}>
          <input placeholder="Rule name" maxLength={120} value={rule.name} onChange={(e) => setRule({ ...rule, name: e.target.value })} />
          <select value={rule.kind} onChange={(e) => setRule({ ...rule, kind: e.target.value as Kind })}>
            {(Object.keys(KIND_LABEL) as Kind[]).map((k) => <option key={k} value={k}>{KIND_LABEL[k]}</option>)}
          </select>
          {rule.kind === 'group' && <input placeholder="Group name" maxLength={120} value={rule.value} onChange={(e) => setRule({ ...rule, value: e.target.value })} />}
          <input style={{ flex: 1, minWidth: 220 }} placeholder="Message they see" maxLength={500} value={rule.message} onChange={(e) => setRule({ ...rule, message: e.target.value })} />
          <input type="number" min={1} max={1000} style={{ width: 90 }} title="Priority" value={rule.priority} onChange={(e) => setRule({ ...rule, priority: Number(e.target.value) })} />
          <button className="btn" disabled={busy} onClick={addRule}>Add rule</button>
        </div>
      </section>

      <section className="card stack">
        <h2>Try it: what would this customer see?</h2>
        <div className="row" style={{ gap: 8, flexWrap: 'wrap', alignItems: 'end' }}>
          <label>Customer group<input value={test.group} onChange={(e) => setTest({ ...test, group: e.target.value })} /></label>
          <label>Customer for (days)<input type="number" min={0} value={test.days} onChange={(e) => setTest({ ...test, days: Number(e.target.value) })} /></label>
          <label className="row" style={{ gap: 6 }}><input type="checkbox" checked={test.owes} onChange={(e) => setTest({ ...test, owes: e.target.checked })} />Owes money</label>
          <button className="btn" disabled={busy} onClick={tryIt}>Show me</button>
        </div>
        {preview && (
          <div className="card">
            <strong>{preview.message}</strong>
            {preview.article && <div className="small">Suggested article: {preview.article}</div>}
            <div className="muted small">Why? {preview.why}</div>
          </div>
        )}
      </section>
    </div>
  );
}
