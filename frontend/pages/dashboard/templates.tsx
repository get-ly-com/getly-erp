import { useRouter } from 'next/router';
import Link from 'next/link';
import { useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import styles from '@/styles/core.module.css';

// Ready-made templates for every module, worded for the company's trade (migrations 1159-1162).
// A manager can save an edited copy; it then shows instead of the ready-made one.

export default function Templates() {
  return <AppShell><TemplatesApp /></AppShell>;
}

type Tpl = {
  module: string; module_name: string; path: string | null; kind: string; key: string;
  title: string; body: Record<string, unknown>; source: string; saved: boolean; saved_at: string | null;
};
type Page = { trade: string | null; code: string | null; can_edit: boolean; items: Tpl[] };

const KINDS: Record<string, string> = {
  email: 'Email', sms: 'Text message', document: 'Document', checklist: 'Checklist', workflow: 'Workflow',
  report: 'Report', dashboard: 'Dashboard', post: 'Post ideas', canned: 'Saved replies', plan: 'Plan',
  agreement: 'Agreement', page: 'Page', policy: 'Policy', job_ad: 'Job advert', interview: 'Interview',
  course: 'Course', template: 'Project template', model: 'Forecast', scenario: 'Scenario', mapping: 'Import',
  review: 'Review', brief: 'Brief', rule: 'Rule', prompt: 'Questions', agenda: 'Agenda'
};
const LABELS: Record<string, string> = {
  subject: 'Subject', body: 'Message', items: 'Items', steps: 'Steps', sections: 'Sections', fields: 'Fields',
  measures: 'Shows', group_by: 'Grouped by', period: 'Period', ideas: 'Ideas', replies: 'Replies', questions: 'Questions',
  lessons: 'Lessons', phases: 'Phases', tiles: 'Tiles', columns: 'Columns', includes: 'Includes'
};
const words = (s: string) => s.replace(/_/g, ' ');
// Templates that can become real records (core.use_template); edit first to add prices like "Sausages (per kg) 12.50"
const USE: Record<string, string> = {
  'revenue/document/price_list': 'Add to Inventory',
  'accounting/checklist/accounts': 'Add to my accounts'
};
const sourceLabel = (src: string) => src === 'base' ? 'Every business'
  : src.startsWith('pack:') ? 'Your trade' : 'Your sector';

// Plain text for copying into another app
function asText(t: Tpl): string {
  const out = [t.title, ''];
  for (const [k, v] of Object.entries(t.body)) {
    const label = LABELS[k] || words(k);
    if (Array.isArray(v)) out.push(`${label}:`, ...v.map((x) => `- ${typeof x === 'string' ? x : JSON.stringify(x)}`), '');
    else if (typeof v === 'string') out.push(k === 'body' ? v : `${label}: ${v}`, '');
    else out.push(`${label}: ${JSON.stringify(v)}`, '');
  }
  return out.join('\n').trim();
}

function Body({ body }: { body: Record<string, unknown> }) {
  return (
    <div className="stack" style={{ gap: 8 }}>
      {Object.entries(body).map(([k, v]) => (
        <div key={k}>
          <span className="stat-label">{LABELS[k] || words(k)}</span>
          {Array.isArray(v) ? (
            k === 'fields' || k === 'measures' || k === 'columns'
              ? <p className="small muted">{v.map((x) => words(String(x))).join(', ')}</p>
              : <ul className="small" style={{ margin: '4px 0 0', paddingLeft: 18 }}>{v.map((x, i) => <li key={i}>{typeof x === 'string' ? x : JSON.stringify(x)}</li>)}</ul>
          ) : typeof v === 'string'
            ? <p className="small" style={{ whiteSpace: 'pre-wrap', margin: '4px 0 0' }}>{k === 'group_by' || k === 'period' ? words(v) : v}</p>
            : <p className="small muted">{typeof v === 'object' && v ? Object.entries(v as Record<string, unknown>).map(([a, b]) => `${words(a)}: ${b}`).join(', ') : String(v)}</p>}
        </div>
      ))}
    </div>
  );
}

// Strings edit as text; lists of strings edit one per line; anything else stays as it is.
function Editor({ tpl, busy, onSave, onCancel }: { tpl: Tpl; busy: boolean; onSave: (title: string, body: Record<string, unknown>) => void; onCancel: () => void }) {
  const [title, setTitle] = useState(tpl.title);
  const [draft, setDraft] = useState<Record<string, string>>(() => {
    const d: Record<string, string> = {};
    for (const [k, v] of Object.entries(tpl.body)) {
      if (typeof v === 'string') d[k] = v;
      else if (Array.isArray(v) && v.every((x) => typeof x === 'string')) d[k] = (v as string[]).join('\n');
    }
    return d;
  });
  const save = () => {
    const body: Record<string, unknown> = { ...tpl.body };
    for (const [k, v] of Object.entries(draft)) {
      body[k] = Array.isArray(tpl.body[k]) ? v.split('\n').map((s) => s.trim()).filter(Boolean) : v;
    }
    onSave(title, body);
  };
  return (
    <form className="stack" style={{ gap: 10 }} onSubmit={(e) => { e.preventDefault(); save(); }}>
      <label className="small">Name
        <input value={title} maxLength={200} required onChange={(e) => setTitle(e.target.value)} />
      </label>
      {Object.keys(draft).map((k) => (
        <label key={k} className="small">{LABELS[k] || words(k)}{Array.isArray(tpl.body[k]) ? ' (one per line)' : ''}
          <textarea rows={Math.min(10, Math.max(2, draft[k].split('\n').length + 1))} value={draft[k]}
            onChange={(e) => setDraft({ ...draft, [k]: e.target.value })} />
        </label>
      ))}
      <div className={styles.chips}>
        <button type="submit" className="small primary" disabled={busy}>Save our version</button>
        <button type="button" className="small ghost" onClick={onCancel}>Cancel</button>
      </div>
    </form>
  );
}

function TemplatesApp() {
  const router = useRouter();
  const [page, setPage] = useState<Page | null>(null);
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [kind, setKind] = useState('all');
  const [open, setOpen] = useState<string | null>(null);
  const [editing, setEditing] = useState<string | null>(null);
  const { busy, run } = useSubmit();
  const moduleFilter = typeof router.query.module === 'string' ? router.query.module : '';

  const load = () => rpc<Page>('core', 'templates_page')
    .then((p) => { setPage(p); setError(''); })
    .catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const id = (t: Tpl) => `${t.module}/${t.kind}/${t.key}`;
  const items = page?.items || [];
  const modules = useMemo(() => {
    const m = new Map<string, string>();
    items.forEach((t) => m.set(t.module, t.module_name));
    return [...m.entries()].sort((a, b) => a[1].localeCompare(b[1]));
  }, [items]);
  const kinds = useMemo(() => [...new Set(items.map((t) => t.kind))].sort((a, b) => (KINDS[a] || a).localeCompare(KINDS[b] || b)), [items]);
  const view = items.filter((t) =>
    (!moduleFilter || t.module === moduleFilter) &&
    (kind === 'all' || t.kind === kind) &&
    (!search || `${t.title} ${t.module_name} ${KINDS[t.kind] || t.kind} ${JSON.stringify(t.body)}`.toLowerCase().includes(search.toLowerCase())));
  const groups = useMemo(() => {
    const g = new Map<string, Tpl[]>();
    view.forEach((t) => g.set(t.module_name, [...(g.get(t.module_name) || []), t]));
    return [...g.entries()];
  }, [view]);
  const specific = items.filter((t) => t.source !== 'base').length;
  const saved = items.filter((t) => t.saved).length;

  const setModule = (m: string) => router.replace({ pathname: router.pathname, query: m ? { module: m } : {} }, undefined, { shallow: true });

  const copy = async (t: Tpl) => {
    try { await navigator.clipboard.writeText(asText(t)); toast.success('Copied'); }
    catch { toast.error('Your browser blocked copying. Select the text and copy it instead.'); }
  };
  const save = (t: Tpl, title: string, body: Record<string, unknown>) => run(async () => {
    try {
      await rpc('core', 'save_template', { p_module: t.module, p_kind: t.kind, p_key: t.key, p_title: title, p_body: body });
      toast.success('Saved. Your team now sees your version.');
      setEditing(null);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });
  const use = (t: Tpl) => run(async () => {
    try {
      const r = await rpc<{ added: number; skipped: number; what: string; href: string }>('core', 'use_template', { p_module: t.module, p_kind: t.kind, p_key: t.key });
      const noun = r.what === 'accounts' ? (r.added === 1 ? 'account' : 'accounts') : (r.added === 1 ? 'item' : 'items');
      toast.success(r.added ? `Added ${r.added} ${noun}` : `Nothing new to add`, {
        detail: r.skipped ? `${r.skipped} already there, so they were left as they are.` : undefined
      });
    } catch (err: any) { toast.error(err.message); }
  });
  const reset = (t: Tpl) => run(async () => {
    try {
      await rpc('core', 'reset_template', { p_module: t.module, p_kind: t.kind, p_key: t.key });
      toast.success('Back to the ready-made version');
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  return (
    <div className="stack">
      <div className="page-head">
        <div>
          <h1>Templates</h1>
          <p className="muted">Ready-made emails, texts, documents, checklists, workflows and reports for every module, written in the words your {page?.trade ? page.trade.toLowerCase() : 'business'} uses. Copy one, or save your own version for the whole team.</p>
        </div>
      </div>

      {error && <ErrorNotice title="Templates didn’t load" message={error} onRetry={load} />}
      {!page && !error && <div className="stack" role="status" aria-label="Loading templates"><SkeletonStats count={3} /><div className="card"><SkeletonTable rows={5} /></div></div>}

      {page && (
        <>
          <div className="stats">
            <div className="card"><span className="stat-label">Ready for you</span><span className="stat-value">{items.length}</span><span className="muted">{page.trade ? `Set up for ${page.trade}` : <Link href="/dashboard/industries">Pick your trade for more</Link>}</span></div>
            <div className="card"><span className="stat-label">Written for your trade or sector</span><span className="stat-value">{specific}</span><span className="muted">The rest suit any business</span></div>
            <div className="card"><span className="stat-label">Your own versions</span><span className="stat-value">{saved}</span><span className="muted">{page.can_edit ? 'Edit any template to save one' : 'Managers can save versions'}</span></div>
          </div>

          <div className={styles.filters}>
            <label className="sr-only" htmlFor="tpl-search">Find a template</label>
            <input id="tpl-search" type="search" placeholder="Find a template, e.g. reminder, invoice, onboarding" value={search} onChange={(e) => setSearch(e.target.value)} />
            <label className="sr-only" htmlFor="tpl-module">Module</label>
            <select id="tpl-module" value={moduleFilter} onChange={(e) => setModule(e.target.value)}>
              <option value="">All modules ({modules.length})</option>
              {modules.map(([k, n]) => <option key={k} value={k}>{n}</option>)}
            </select>
            <div className={styles.chips} role="group" aria-label="Type">
              {[['all', 'All types'], ...kinds.map((k) => [k, KINDS[k] || words(k)])].map(([k, label]) => (
                <button key={k} type="button" className={`small ${kind === k ? 'primary' : 'ghost'}`} aria-pressed={kind === k} onClick={() => setKind(k)}>{label}</button>
              ))}
            </div>
          </div>
          <p className="sr-only" role="status" aria-live="polite">{`${view.length} templates shown`}</p>

          {view.length === 0 ? (
            <div className="card"><EmptyState icon="docs" title="No template matches" line="Try another word, module or type." /></div>
          ) : groups.map(([name, list]) => (
            <section key={name} className="card">
              <div className={styles.head}>
                <div><h2>{name}</h2><p className="muted small">{list.length} {list.length === 1 ? 'template' : 'templates'}</p></div>
                {list[0].path && <Link className="small ghost button" href={list[0].path}>Open {name}</Link>}
              </div>
              <ul className={styles.feed}>
                {list.map((t) => (
                  <li key={id(t)} style={{ gridTemplateColumns: 'minmax(0, 1fr)' }}>
                    <div className={styles.packHead}>
                      <button type="button" className="ghost small" aria-expanded={open === id(t)} onClick={() => setOpen(open === id(t) ? null : id(t))} style={{ textAlign: 'left' }}>
                        <strong>{t.title}</strong>
                      </button>
                      <span className={styles.meta}>
                        <span className="badge">{KINDS[t.kind] || words(t.kind)}</span>
                        {t.saved ? <span className="badge approved">Our version</span> : t.source !== 'base' && <span className="badge">{sourceLabel(t.source)}</span>}
                      </span>
                    </div>
                    {open === id(t) && (
                      <div className="stack" style={{ gap: 10, paddingTop: 8 }}>
                        {editing === id(t)
                          ? <Editor tpl={t} busy={busy} onCancel={() => setEditing(null)} onSave={(title, body) => save(t, title, body)} />
                          : <Body body={t.body} />}
                        {editing !== id(t) && (
                          <div className={styles.chips}>
                            <button type="button" className="small primary" onClick={() => copy(t)}>Copy</button>
                            {page.can_edit && USE[id(t)] && <button type="button" className="small ghost" disabled={busy} onClick={() => use(t)}>{USE[id(t)]}</button>}
                            {page.can_edit && <button type="button" className="small ghost" onClick={() => setEditing(id(t))}>Edit</button>}
                            {page.can_edit && t.saved && <button type="button" className="small ghost" disabled={busy} onClick={() => reset(t)}>Use ready-made version</button>}
                          </div>
                        )}
                        <p className="small muted">Words in curly brackets, like {'{name}'}, are filled in when you send or print it.</p>
                      </div>
                    )}
                  </li>
                ))}
              </ul>
            </section>
          ))}
        </>
      )}
    </div>
  );
}
