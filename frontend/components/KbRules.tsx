import { FormEvent, useEffect, useState } from 'react';
import { ago } from '@/components/DocsUi';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Icon from '@/components/Icon';
import { SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import d from '@/styles/docs.module.css';

// kb-blog (8481): no-code automation rules for the knowledge base.
// "When <trigger> [if <condition>] then <action>", per space or for everything. Rules only, no AI.
// The database runs them (triggers + a daily job), logs every run, and stops loops.

type Rule = {
  id: string; name: string; space_id: string | null; space: string | null; trigger_kind: string;
  conditions: Record<string, string>; action: string; args: Record<string, any>; enabled: boolean;
  run_count: number; last_run_at: string | null; created_by: string | null;
};
type Run = { id: string; rule: string; page_id: string | null; page_title: string | null; trigger_kind: string; status: 'done' | 'skipped' | 'failed'; detail: string; created_at: string };
type Member = { id: string; email: string; role: string; is_me: boolean };
type Option = { id: string; name: string };

export const TRIGGERS: Record<string, string> = {
  page_created: 'A page is created', page_updated: 'A page is updated', page_verified: 'A page is verified',
  review_overdue: 'A page review is overdue', comment_added: 'A comment is added', label_added: 'A label is added',
  blog_published: 'A blog post is published', task_overdue: 'A page task is overdue'
};
export const ACTIONS: Record<string, string> = {
  notify: 'Tell people', add_label: 'Add a label', set_review: 'Set the review status', assign_task: 'Give someone a task',
  move: 'Move the page', archive: 'Archive the page', post_chat: 'Post in team chat'
};
const ROLES: Record<string, string> = { owner: 'Owners', admin: 'Admins', accountant: 'Accountants', viewer: 'Viewers' };

type RuleFormState = { name: string; space_id: string; trigger_kind: string; action: string; cond_field: string; cond_value: string; args: Record<string, any> };
const EMPTY: RuleFormState = { name: '', space_id: '', trigger_kind: 'page_created', action: 'notify', cond_field: '', cond_value: '', args: {} };

function describe(r: Rule, spaces: Option[], pages: Option[], members: Member[]) {
  const who = (id: string) => members.find((m) => m.id === id)?.email || 'someone';
  const c = r.conditions || {};
  const ifs = [
    c.space_id && `in ${spaces.find((s) => s.id === c.space_id)?.name || 'a space'}`,
    c.label && `labelled ${c.label}`,
    c.owner_id && `owned by ${who(c.owner_id)}`,
    c.author_id && `written by ${who(c.author_id)}`,
    c.under_page && `under ${pages.find((p) => p.id === c.under_page)?.name || 'a page'}`
  ].filter(Boolean);
  return `When ${TRIGGERS[r.trigger_kind]?.toLowerCase() || r.trigger_kind}${r.space ? ` in ${r.space}` : ''}${ifs.length ? `, if ${ifs.join(' and ')}` : ''}, then ${ACTIONS[r.action]?.toLowerCase() || r.action}.`;
}

export function RulesDrawer({ open, onClose, spaces, pages }: { open: boolean; onClose: () => void; spaces: Option[]; pages: Option[] }) {
  const [tab, setTab] = useState<'rules' | 'log'>('rules');
  const [data, setData] = useState<{ can_manage: boolean; rules: Rule[]; channels: Option[] } | null>(null);
  const [runs, setRuns] = useState<Run[] | null>(null);
  const [members, setMembers] = useState<Member[]>([]);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Rule | 'new' | null>(null);

  const load = () => rpc<{ can_manage: boolean; rules: Rule[]; channels: Option[] }>('docs', 'kb_rules_list')
    .then((r) => { setData(r); setError(''); }).catch((err) => setError(err.message));
  const loadRuns = () => rpc<Run[]>('docs', 'kb_rule_runs_list', { p_rule: null, p_limit: 200 }).then(setRuns).catch((err) => setError(err.message));

  useEffect(() => {
    if (!open) return;
    setData(null); setEditing(null); setTab('rules'); load();
    rpc<Member[]>('docs', 'members').then(setMembers).catch(() => setMembers([]));
  }, [open]);
  useEffect(() => { if (open && tab === 'log') { setRuns(null); loadRuns(); } }, [tab, open]);

  const manage = async (r: Rule, action: 'on' | 'off' | 'delete') => {
    if (action === 'delete' && !window.confirm(`Delete the rule “${r.name}”? Its run log goes too.`)) return;
    try {
      await rpc('docs', 'kb_rule_manage', { p_rule: r.id, p_action: action });
      toast.success(action === 'delete' ? 'Rule deleted' : action === 'on' ? 'Rule turned on' : 'Rule turned off', { detail: r.name });
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <Drawer open={open} width={720} title="Automation rules" subtitle="When something happens in the knowledge base, do something. No code, no AI." onClose={onClose}>
      <div className="stack">
        <Segmented<'rules' | 'log'> label="Show" value={tab} onChange={setTab} options={[{ value: 'rules', label: 'Rules' }, { value: 'log', label: 'Run log' }]} />
        <ErrorNotice message={error} onRetry={tab === 'log' ? loadRuns : load} />
        {tab === 'log' ? (
          !runs ? <SkeletonText lines={5} /> : runs.length === 0 ? (
            <EmptyState compact icon="check" title="No runs yet" line="Each time a rule runs, it shows here." />
          ) : (
            <ul className={d.versionList}>
              {runs.map((u) => (
                <li key={u.id}>
                  <span className={`${d.flag} ${u.status === 'failed' ? d.flagWarn : ''}`}>{u.status === 'done' ? 'Done' : u.status === 'skipped' ? 'Skipped' : 'Failed'}</span>
                  <span className={d.nameStack}>
                    <strong>{u.rule}</strong>
                    <span className="muted">{TRIGGERS[u.trigger_kind] || u.trigger_kind}{u.page_title ? ` · ${u.page_title}` : ''} · {u.detail}</span>
                  </span>
                  <span className="muted">{ago(u.created_at)}</span>
                </li>
              ))}
            </ul>
          )
        ) : !data ? <SkeletonText lines={4} /> : editing ? (
          <RuleForm rule={editing === 'new' ? null : editing} spaces={spaces} pages={pages} members={members} channels={data.channels}
            onCancel={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />
        ) : (
          <>
            {data.can_manage
              ? <div><button type="button" className="primary" onClick={() => setEditing('new')}><Icon name="plus" size={15} /> New rule</button></div>
              : <p className="muted" style={{ margin: 0 }}>Only owners and admins can change rules.</p>}
            {data.rules.length === 0 ? (
              <EmptyState compact icon="sparkle" title="No rules yet" line="For example: when a page is verified, tell the page owner." />
            ) : (
              <ul className={d.versionList}>
                {data.rules.map((r) => (
                  <li key={r.id}>
                    <span className={`${d.flag} ${r.enabled ? '' : d.flagWarn}`}>{r.enabled ? 'On' : 'Off'}</span>
                    <span className={d.nameStack}>
                      <strong>{r.name}</strong>
                      <span className="muted">{describe(r, spaces, pages, members)}</span>
                      <span className="muted small">Ran {r.run_count} {r.run_count === 1 ? 'time' : 'times'}{r.last_run_at ? `, last ${ago(r.last_run_at)}` : ''}</span>
                    </span>
                    {data.can_manage && (
                      <span className={d.inlineActions}>
                        <button type="button" className="small" onClick={() => manage(r, r.enabled ? 'off' : 'on')}>{r.enabled ? 'Turn off' : 'Turn on'}</button>
                        <button type="button" className="small" onClick={() => setEditing(r)}>Edit</button>
                        <button type="button" className="small" onClick={() => manage(r, 'delete')}>Delete</button>
                      </span>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </>
        )}
      </div>
    </Drawer>
  );
}

function RuleForm({ rule, spaces, pages, members, channels, onCancel, onSaved }: {
  rule: Rule | null; spaces: Option[]; pages: Option[]; members: Member[]; channels: Option[]; onCancel: () => void; onSaved: () => void;
}) {
  const firstCond = rule ? Object.entries(rule.conditions || {})[0] : undefined;
  const [f, setF] = useState<RuleFormState>(rule ? {
    name: rule.name, space_id: rule.space_id || '', trigger_kind: rule.trigger_kind, action: rule.action,
    cond_field: firstCond?.[0] || '', cond_value: firstCond?.[1] || '', args: { ...rule.args }
  } : { ...EMPTY, args: { who: ['owner'] } });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (patch: Partial<typeof f>) => setF({ ...f, ...patch });
  const setArg = (key: string, value: any) => setF({ ...f, args: { ...f.args, [key]: value } });
  const toggleIn = (key: string, value: string) => {
    const list: string[] = Array.isArray(f.args[key]) ? f.args[key] : [];
    setArg(key, list.includes(value) ? list.filter((x) => x !== value) : [...list, value]);
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const conditions = f.cond_field && f.cond_value ? { [f.cond_field]: f.cond_value } : {};
        await rpc('docs', 'kb_rule_save', { p_rule: rule?.id || null, p_data: {
          name: f.name, space_id: f.space_id || null, trigger_kind: f.trigger_kind, action: f.action, conditions, args: f.args
        } });
        toast.success('Rule saved', { detail: f.name });
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const personSelect = (value: string, onChange: (v: string) => void, extra?: { value: string; label: string }[]) => (
    <select value={value} onChange={(e) => onChange(e.target.value)}>
      <option value="">Pick</option>
      {extra?.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
      {members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
    </select>
  );

  return (
    <form className="stack" onSubmit={submit}>
      <ErrorNotice message={error} />
      <label>Rule name<input required maxLength={120} value={f.name} onChange={(e) => set({ name: e.target.value })} placeholder="For example: Tell owners when pages are verified" /></label>
      <label>Where
        <select value={f.space_id} onChange={(e) => set({ space_id: e.target.value })}>
          <option value="">Whole knowledge base</option>
          {spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}
        </select>
      </label>
      <label>When
        <select value={f.trigger_kind} onChange={(e) => set({ trigger_kind: e.target.value })}>
          {Object.entries(TRIGGERS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </select>
      </label>
      <div className={d.inlineActions}>
        <label>Only if (optional)
          <select value={f.cond_field} onChange={(e) => set({ cond_field: e.target.value, cond_value: '' })}>
            <option value="">Always</option>
            <option value="space_id">The page is in a space</option>
            <option value="label">The page has a label</option>
            <option value="owner_id">The page owner is</option>
            <option value="author_id">The page was written by</option>
            <option value="under_page">The page is under</option>
          </select>
        </label>
        {f.cond_field === 'space_id' && <label>Space<select value={f.cond_value} onChange={(e) => set({ cond_value: e.target.value })}><option value="">Pick</option>{spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>}
        {f.cond_field === 'label' && <label>Label<input maxLength={40} value={f.cond_value} onChange={(e) => set({ cond_value: e.target.value })} /></label>}
        {(f.cond_field === 'owner_id' || f.cond_field === 'author_id') && <label>Person{personSelect(f.cond_value, (v) => set({ cond_value: v }))}</label>}
        {f.cond_field === 'under_page' && <label>Page<select value={f.cond_value} onChange={(e) => set({ cond_value: e.target.value })}><option value="">Pick</option>{pages.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>}
      </div>
      <label>Then
        <select value={f.action} onChange={(e) => set({ action: e.target.value, args: e.target.value === 'notify' ? { who: ['owner'] } : {} })}>
          {Object.entries(ACTIONS).map(([k, v]) => <option key={k} value={k} disabled={k === 'post_chat' && channels.length === 0}>{v}{k === 'post_chat' && channels.length === 0 ? ' (no chat channels)' : ''}</option>)}
        </select>
      </label>

      {f.action === 'notify' && (
        <fieldset className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small muted">Who to tell (in Updates, and by email if they chose it)</legend>
          {[['owner', 'The page owner'], ['author', 'Whoever wrote the page'], ['watchers', 'People watching the page']].map(([k, label]) => (
            <label key={k} className={d.check}><input type="checkbox" checked={(f.args.who || []).includes(k)} onChange={() => toggleIn('who', k)} /> {label}</label>
          ))}
          {Object.entries(ROLES).map(([k, label]) => (
            <label key={k} className={d.check}><input type="checkbox" checked={(f.args.roles || []).includes(k)} onChange={() => toggleIn('roles', k)} /> All {label.toLowerCase()}</label>
          ))}
          <label>Also tell<select multiple value={f.args.users || []} onChange={(e) => setArg('users', Array.from(e.target.selectedOptions).map((o) => o.value))}>
            {members.map((m) => <option key={m.id} value={m.id}>{m.email}</option>)}
          </select></label>
          <label>Message<input maxLength={300} value={f.args.message || ''} onChange={(e) => setArg('message', e.target.value)} placeholder="Optional. The rule name is used if empty." /></label>
        </fieldset>
      )}
      {f.action === 'add_label' && <label>Label to add<input required maxLength={40} value={f.args.label || ''} onChange={(e) => setArg('label', e.target.value)} /></label>}
      {f.action === 'set_review' && (
        <label>Review status<select value={f.args.status || ''} onChange={(e) => setArg('status', e.target.value)}>
          <option value="">Pick</option><option value="needs_review">Needs review</option><option value="none">No status</option>
        </select></label>
      )}
      {f.action === 'assign_task' && (
        <>
          <label>Task<input required maxLength={300} value={f.args.title || ''} onChange={(e) => setArg('title', e.target.value)} placeholder="For example: Check this page is still right" /></label>
          <label>Give it to{personSelect(f.args.assignee || '', (v) => setArg('assignee', v), [{ value: 'owner', label: 'The page owner' }, { value: 'author', label: 'Whoever wrote the page' }])}</label>
          <label>Due in (days, optional)<input type="number" min={0} max={365} value={f.args.due_days ?? ''} onChange={(e) => setArg('due_days', e.target.value)} /></label>
        </>
      )}
      {f.action === 'move' && (
        <div className={d.inlineActions}>
          <label>Into page<select value={f.args.parent_id || ''} onChange={(e) => setArg('parent_id', e.target.value)}><option value="">None</option>{pages.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}</select></label>
          <label>Or top of space<select value={f.args.space_id || ''} onChange={(e) => setArg('space_id', e.target.value)}><option value="">None</option>{spaces.map((s) => <option key={s.id} value={s.id}>{s.name}</option>)}</select></label>
        </div>
      )}
      {f.action === 'post_chat' && (
        <>
          <label>Channel<select value={f.args.channel_id || ''} onChange={(e) => setArg('channel_id', e.target.value)}><option value="">Pick</option>{channels.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <label>Message<input maxLength={300} value={f.args.message || ''} onChange={(e) => setArg('message', e.target.value)} placeholder="The page title and link are added" /></label>
        </>
      )}
      <p className="muted small" style={{ margin: 0 }}>A rule never sets itself off again, and a chain of rules stops after three steps.</p>
      <div className={d.inlineActions}>
        <button type="submit" className="primary" disabled={busy}>Save rule</button>
        <button type="button" onClick={onCancel}>Cancel</button>
      </div>
    </form>
  );
}
