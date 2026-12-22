import { ReactNode, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { FeedForm, GroupForm, RuleForm } from '@/components/SocialAutomationForms';
import { PlatformMark, accountLabel, formatWhen } from '@/components/SocialForms';
import SocialNav from '@/components/SocialNav';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import ss from '@/styles/social.module.css';

export default function SocialAutomation() {
  return <AppShell><Automation /></AppShell>;
}

type Kind = 'group' | 'rule' | 'feed';
const FORMS = { group: GroupForm, rule: RuleForm, feed: FeedForm };
const METRIC: Record<string, string> = { likes: 'likes', comments: 'comments', shares: 'shares' };

function Automation() {
  const [data, setData] = useState<any>(null);
  const [accounts, setAccounts] = useState<any[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<{ kind: Kind; row: any } | null>(null);
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [all, list] = await Promise.all([rpc('social', 'automation', {}), api.get('/api/social-media/accounts')]);
      setData(all);
      setAccounts(list);
      setError('');
    } catch (err: any) { setError(err.message); }
  };
  useEffect(() => { load(); }, []);

  const act = (work: () => Promise<unknown>, done: string) => run(async () => {
    try { await work(); await load(); toast.success(done); } catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remove = (kind: Kind, row: any) => run(async () => {
    if (!(await confirmDialog(`Delete “${row.name}”? Posts already made stay as they are.`))) return;
    try { await rpc('social', 'delete_automation', { p_kind: kind, p_id: row.id }); await load(); toast.success('Deleted'); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const toggle = (fn: string, row: any) => act(() => rpc('social', fn, { p_id: row.id, p_data: { ...row, is_active: !row.is_active } }), row.is_active ? 'Turned off' : 'Turned on');

  const active = accounts.filter((a) => a.is_active);
  const marks = (ids: string[]) => ids.map((id) => accounts.find((a) => a.id === id)).filter(Boolean)
    .map((a) => <span key={a.id} style={{ marginRight: 8, whiteSpace: 'nowrap' }}><PlatformMark platform={a.platform} /> {a.handle}</span>);
  const buttons = (kind: Kind, row: any, allowed: boolean, fn?: string) => allowed && (
    <div className={`row-actions ${ss.itemActions}`}>
      <button className="small" aria-label={`Edit ${row.name}`} onClick={() => setEditing({ kind, row })}>Edit</button>
      {fn && <button className="small" disabled={busy} aria-label={`Turn ${row.is_active ? 'off' : 'on'} ${row.name}`} onClick={() => toggle(fn, row)}>{row.is_active ? 'Turn off' : 'Turn on'}</button>}
      <button className="small ghost danger" disabled={busy} aria-label={`Delete ${row.name}`} onClick={() => remove(kind, row)}>Delete</button>
    </div>
  );
  const status = (row: any) => <span className={`badge ${row.is_active ? 'active' : 'inactive'}`}>{row.is_active ? 'On' : 'Off'}</span>;

  const section = (kind: Kind, title: string, line: string, rows: any[], allowed: boolean, head: string[], cells: (row: any) => ReactNode[], fn?: string) => (
    <section className="card stack" aria-labelledby={`auto-${kind}`}>
      <div className={ss.statusBar} style={{ margin: 0 }}>
        <div style={{ flex: 1 }}><h2 id={`auto-${kind}`} style={{ margin: 0 }}>{title}</h2><p className="muted" style={{ margin: '4px 0 0' }}>{line}</p></div>
        {allowed && active.length > 0 && <button onClick={() => setEditing({ kind, row: {} })}>Add {kind === 'rule' ? 'rule' : kind}</button>}
      </div>
      {rows.length > 0 && (
        <div className="table-wrap">
          <table>
            <caption className="sr-only">{title}</caption>
            <thead><tr>{head.map((h) => <th key={h}>{h}</th>)}<th><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{rows.map((row) => <tr key={row.id}>{cells(row).map((cell, i) => <td key={i}>{cell}</td>)}<td>{buttons(kind, row, allowed, fn)}</td></tr>)}</tbody>
          </table>
        </div>
      )}
    </section>
  );

  const Form = editing ? FORMS[editing.kind] : null;
  return (
    <div className="stack">
      <SocialNav />
      <div className="page-head"><div>
        <h1>Automation</h1>
        <p className="muted">Post from a feed, add a comment when a post does well, and pick several accounts at once.</p>
      </div></div>
      {error && <ErrorNotice title={data ? undefined : 'Automation didn’t load'} message={error} onRetry={load} />}
      {!data && !error && <div className="card"><SkeletonTable rows={3} columns={4} /></div>}
      {data && (
        <>
          {active.length === 0 && <div className="card"><EmptyState icon="social" title="Connect an account first" line="Feeds, boost rules and groups all work with your accounts." action={{ label: 'Go to accounts', href: '/dashboard/social/accounts' }} /></div>}
          {!data.can_manage && <p className="notice" style={{ margin: 0 }}>Only owners and admins can change feeds and boost rules, because they post without anyone checking first.</p>}
          {section('feed', 'Feeds', 'Turn new items on your blog or news page into posts.', data.feeds, data.can_manage, ['Feed', 'Accounts', 'Makes', 'Last checked', 'Status'], (f) => [
            <><strong>{f.name}</strong><div className="muted small">{f.url}</div></>, marks(f.account_ids), <>{f.mode === 'draft' ? 'Drafts' : 'Scheduled posts'}<div className="muted small">{f.made} so far</div></>,
            <>{f.last_checked_at ? formatWhen(f.last_checked_at) : 'Not yet'}{f.last_error && <div className="error small">{f.last_error}</div>}</>, status(f)], 'save_feed')}
          {section('rule', 'Boost rules', 'When a post reaches a number, add one more comment under it.', data.rules, data.can_manage, ['Rule', 'When', 'Accounts', 'Sent', 'Status'], (r) => [
            <><strong>{r.name}</strong><div className="muted small">{r.body.slice(0, 100)}</div></>, `${Number(r.at_least).toLocaleString()} ${METRIC[r.metric]}`,
            r.account_id ? accountLabel(accounts.find((a) => a.id === r.account_id)) : 'Every account', r.sent, status(r)], 'save_rule')}
          {section('group', 'Account groups', 'Choose several accounts with one click when you write a post.', data.groups, data.can_edit, ['Group', 'Accounts'], (g) => [<strong key="n">{g.name}</strong>, marks(g.account_ids)])}
        </>
      )}
      {editing && Form && <Form row={editing.row} accounts={active} onClose={() => setEditing(null)} onSaved={() => { load(); toast.success('Saved'); }} />}
    </div>
  );
}
