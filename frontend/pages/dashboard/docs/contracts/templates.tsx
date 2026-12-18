import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import Icon from '@/components/Icon';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import d from '@/styles/docs.module.css';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { KIND_LABEL, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import type { Clm } from './index';
import { PlaybookModal, playbookSummary, usePlaybook } from '@/components/ClausePlaybook';

export default function ContractTemplates() {
  return <AppShell><TemplatesApp /></AppShell>;
}

const STANDARD = ['company', 'counterparty', 'start_date', 'end_date', 'value', 'notice_days', 'renewal_months'];

function TemplatesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const isManager = account?.isManager === true;
  // Clause playbook (migration 1598). Stays null and hidden until it exists.
  const { playbook, reload: reloadPlaybook } = usePlaybook();
  const [playbookFor, setPlaybookFor] = useState<Clm['clauses'][number] | null>(null);
  const [data, setData] = useState<Clm | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'templates' | 'clauses'>('templates');
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<{ kind: 'template' | 'clause'; row?: any } | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Clm>('revenue', 'clm_overview'));
      setError('');
    } catch (err) { setError(errorText(err)); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const head = (
    <div className="page-head">
      <div>
        <h1>Clauses and templates</h1>
        <p className="muted">Write each clause once, then build templates from them. Use {'{{name}}'} for anything that changes per contract.</p>
      </div>
      {canEdit && <button className="primary" onClick={() => setEditing({ kind: tab === 'templates' ? 'template' : 'clause' })}>{tab === 'templates' ? 'New template' : 'New clause'}</button>}
    </div>
  );

  if (error && !data) return <div className={`stack ${d.page}`}><DocsNav />{head}<ErrorNotice title="Clauses and templates didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className={`stack ${d.page}`} aria-busy="true"><DocsNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={5} columns={4} /></div>;

  const q = search.trim().toLowerCase();
  const clauseById = new Map(data.clauses.map((c) => [c.id, c]));
  // A template is broken when one of its clauses was deleted or switched off
  const brokenTemplate = (t: Clm['templates'][number]) => t.is_active && t.clause_ids.some((id) => !clauseById.get(id)?.is_active);
  const broken = data.templates.filter(brokenTemplate);
  const unused = data.clauses.filter((c) => c.is_active && c.used_in === 0);
  const templates = data.templates.filter((t) => !q || `${t.name} ${KIND_LABEL[t.kind]}`.toLowerCase().includes(q));
  const clauses = data.clauses.filter((c) => !q || `${c.title} ${c.category} ${c.body}`.toLowerCase().includes(q));
  const shownCount = tab === 'templates' ? templates.length : clauses.length;

  return (
    <div className={`stack ${d.page}`}>
      <DocsNav />
      {head}
      <div className="stats">
        <Stat label="Templates in use" value={data.templates.filter((t) => t.is_active).length} note={`${data.templates.length} in total`} />
        <Stat label="Clauses" value={data.clauses.filter((c) => c.is_active).length} note={`${unused.length} not in any template`} />
        <Stat label="Templates to fix" value={broken.length} tone={broken.length ? 'warn' : 'good'} note={broken.length ? 'Use a clause that is off or gone' : 'Every template is complete'} />
      </div>

      {broken.length > 0 && (
        <section className={`card ${d.attention}`} aria-labelledby="tpl-attention">
          <h2 id="tpl-attention"><Icon name="warn" size={16} /> Needs attention</h2>
          <ul className={d.attentionList}>
            {broken.map((t) => (
              <li key={t.id}><span className={`${d.flag} ${d.flagWarn}`}>Clause off or missing</span><strong>{t.name}</strong>
                {canEdit && <button type="button" className={`small ${d.linkButton}`} onClick={() => { setTab('templates'); setEditing({ kind: 'template', row: t }); }}>Fix template</button>}</li>
            ))}
          </ul>
        </section>
      )}

      <div className={d.filterBar}>
        <Segmented<'templates' | 'clauses'> label="Show" value={tab} onChange={setTab}
          options={[{ value: 'templates', label: `Templates ${templates.length}` }, { value: 'clauses', label: `Clause library ${clauses.length}` }]} />
        <input type="search" aria-label={tab === 'templates' ? 'Search templates' : 'Search clauses'} placeholder={tab === 'templates' ? 'Search templates' : 'Search clause title or text'} value={search} onChange={(e) => setSearch(e.target.value)} />
        <span className={d.filterCount} role="status" aria-live="polite">{shownCount} shown</span>
      </div>

      {tab === 'templates' ? (data.templates.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No templates yet" line={data.clauses.length ? 'Pick clauses in the order they should appear.' : 'Add some clauses first, then build a template from them.'}
          action={canEdit ? { label: data.clauses.length ? 'New template' : 'New clause', onClick: () => { if (!data.clauses.length) setTab('clauses'); setEditing({ kind: data.clauses.length ? 'template' : 'clause' }); } } : undefined} /></div>
      ) : templates.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No templates match" line="Try another word." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Contract templates</caption>
            <thead><tr><th scope="col">Template</th><th scope="col" className={d.hideSm}>Kind</th><th scope="col" className="num">Clauses</th><th scope="col" className={d.hideSm}>Term</th><th scope="col" className={d.hideSm}>Renewal</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {templates.map((t) => (
                <tr key={t.id}>
                  <td><strong>{t.name}</strong>{!t.is_active && <> <span className="badge inactive">Off</span></>}
                    {brokenTemplate(t) && <div className={`${d.flag} ${d.flagWarn}`}><Icon name="warn" size={14} /> A clause is off or missing</div>}
                    {t.variables.length > 0 && <div className="muted small">Asks for {t.variables.map((v) => v.label || v.key).join(', ')}</div>}</td>
                  <td className={d.hideSm}>{KIND_LABEL[t.kind]}</td>
                  <td className="num">{t.clause_ids.length}</td>
                  <td className={d.hideSm}>{t.term_months ? `${t.term_months} months` : 'Open-ended'}<div className="muted small">{t.notice_days} days notice</div></td>
                  <td className={d.hideSm}>{t.auto_renew ? `Renews for ${t.renewal_months} months` : 'Does not renew'}</td>
                  <td>{canEdit && <button className="small" aria-label={`Edit template ${t.name}`} onClick={() => setEditing({ kind: 'template', row: t })}>Edit</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )) : (data.clauses.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No clauses yet" line="Start with the ones every contract has: term, payment, confidentiality and governing law."
          action={canEdit ? { label: 'New clause', onClick: () => setEditing({ kind: 'clause' }) } : undefined} /></div>
      ) : clauses.length === 0 ? (
        <div className="card"><EmptyState compact icon="search" title="No clauses match" line="Try another word." action={{ label: 'Clear search', onClick: () => setSearch('') }} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">Clause library</caption>
            <thead><tr><th scope="col">Clause</th><th scope="col" className={d.hideSm}>Category</th><th scope="col" className={d.hideSm}>Text</th><th scope="col" className="num">Used in</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {clauses.map((c) => (
                <tr key={c.id}>
                  <td><strong>{c.title}</strong>{!c.is_active && <> <span className="badge inactive">Off</span></>}<div className={`muted small ${d.showSm}`}>{c.category}</div>
                    {playbook && playbookSummary(playbook[c.id]) && <div className="muted small">{playbookSummary(playbook[c.id])}</div>}</td>
                  <td className={d.hideSm}>{c.category}</td>
                  <td className={`wrap small ${d.hideSm}`}>{c.body.length > 180 ? `${c.body.slice(0, 180)}…` : c.body}</td>
                  <td className="num">{c.used_in}{c.used_in === 0 && c.is_active && <div className="muted small">Not used</div>}</td>
                  <td><div className="row-actions">{canEdit && <button className="small" aria-label={`Edit clause ${c.title}`} onClick={() => setEditing({ kind: 'clause', row: c })}>Edit</button>}
                    {playbook && isManager && <button className="small" aria-label={`Playbook for ${c.title}`} onClick={() => setPlaybookFor(c)}>Playbook</button>}</div></td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}

      {editing?.kind === 'clause' && <ClauseForm row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
      {editing?.kind === 'template' && <TemplateForm data={data} row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
      {playbookFor && playbook && <PlaybookModal clause={playbookFor} entry={playbook[playbookFor.id]} members={data?.members} onClose={() => setPlaybookFor(null)} onSaved={reloadPlaybook} />}
    </div>
  );
}

function ClauseForm({ row, onClose, onSaved }: { row?: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: row?.title || '', category: row?.category || 'General', body: row?.body || '', is_active: row ? row.is_active : true });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_clause', { p_id: row?.id || null, p_data: form });
      toast.success('Clause saved', { detail: form.title });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };
  return (
    <Modal title={row ? `Edit ${row.title}` : 'New clause'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Title<input required maxLength={160} value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} /></label>
          <label>Category<input required maxLength={60} value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} placeholder="Legal, Commercial, Term" /></label>
        </div>
        <label>Text<textarea required rows={8} maxLength={20000} value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} /></label>
        <p className="muted small">Filled in for you: {STANDARD.map((s) => `{{${s}}}`).join(', ')}. Any other {'{{name}}'} becomes a question on the template.</p>
        <label className={r.check}><input type="checkbox" checked={form.is_active} onChange={(e) => setForm({ ...form, is_active: e.target.checked })} /> In use</label>
        <p className="muted small">Changing a clause changes new contracts only. Contracts already drafted keep their own text.</p>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function TemplateForm({ data, row, onClose, onSaved }: { data: Clm; row?: Clm['templates'][number]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    name: row?.name || '', kind: row?.kind || 'customer', intro: row?.intro || '', term_months: row?.term_months ?? 12, notice_days: row?.notice_days ?? 30,
    auto_renew: row?.auto_renew ?? false, renewal_months: row?.renewal_months ?? 12, is_active: row ? row.is_active : true
  });
  const [clauses, setClauses] = useState<string[]>(row?.clause_ids || []);
  const [vars, setVars] = useState<{ key: string; label: string; default?: string }[]>(row?.variables || []);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string, v: any) => setForm((f) => ({ ...f, [k]: v }));
  const move = (i: number, by: number) => { const list = clauses.slice(); const [x] = list.splice(i, 1); list.splice(i + by, 0, x); setClauses(list); };

  // Questions the template needs: every {{name}} in its text that isn't filled in automatically
  const found = Array.from(new Set([form.intro, ...clauses.map((id) => data.clauses.find((c) => c.id === id)?.body || '')].join('\n')
    .match(/\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g)?.map((m) => m.replace(/[{}\s]/g, '')) || [])).filter((k) => !STANDARD.includes(k));
  const allVars = found.map((k) => vars.find((v) => v.key === k) || { key: k, label: k.replace(/_/g, ' ').replace(/^./, (s) => s.toUpperCase()), default: '' });
  const setVar = (key: string, changes: any) => setVars([...allVars.filter((v) => v.key !== key), { ...allVars.find((v) => v.key === key)!, ...changes }]);

  const submit = (e: FormEvent) => { e.preventDefault(); run(async () => {
    try {
      await rpc('revenue', 'save_contract_template', { p_id: row?.id || null, p_data: { ...form, clause_ids: clauses, variables: allVars } });
      toast.success('Template saved', { detail: form.name });
      await onSaved();
      onClose();
    } catch (err) { setError(errorText(err)); }
  }); };

  return (
    <Modal title={row ? `Edit ${row.name}` : 'New template'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Kind<select value={form.kind} onChange={(e) => set('kind', e.target.value)}>{Object.entries(KIND_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Term (months)<input type="number" min="1" max="240" value={form.term_months ?? ''} onChange={(e) => set('term_months', e.target.value)} /></label>
          <label>Notice (days)<input type="number" min="0" max="730" value={form.notice_days} onChange={(e) => set('notice_days', e.target.value)} /></label>
          <label>Renews for (months)<input type="number" min="1" max="120" value={form.renewal_months} onChange={(e) => set('renewal_months', e.target.value)} /></label>
        </div>
        <label className={r.check}><input type="checkbox" checked={form.auto_renew} onChange={(e) => set('auto_renew', e.target.checked)} /> Renews on its own unless notice is given</label>
        <label>Opening text<textarea rows={3} maxLength={20000} value={form.intro} onChange={(e) => set('intro', e.target.value)} placeholder="SUPPLY AGREEMENT. {{company}} and {{counterparty}} agree as follows." /></label>

        <h4 className={r.title} style={{ marginTop: 'var(--s-3)' }}>Clauses, in order</h4>
        <ol className={r.clauseList}>
          {clauses.map((id, i) => (
            <li key={id}><span>{i + 1}. {data.clauses.find((c) => c.id === id)?.title || 'Missing clause'}</span>
              <button type="button" className="small" disabled={i === 0} onClick={() => move(i, -1)} aria-label={`Move clause ${i + 1} up`}>Up</button>
              <button type="button" className="small" disabled={i === clauses.length - 1} onClick={() => move(i, 1)} aria-label={`Move clause ${i + 1} down`}>Down</button>
              <button type="button" className="small danger" aria-label={`Remove clause ${i + 1} from this template`} onClick
={() => setClauses(clauses.filter((x) => x !== id))}>Remove</button></li>
          ))}
        </ol>
        <select aria-label="Add a clause" value="" onChange={(e) => e.target.value && setClauses([...clauses, e.target.value])} style={{ marginTop: 8 }}>
          <option value="">Add a clause…</option>
          {data.clauses.filter((c) => c.is_active && !clauses.includes(c.id)).map((c) => <option key={c.id} value={c.id}>{c.category}: {c.title}</option>)}
        </select>

        {allVars.length > 0 && (
          <>
            <h4 className={r.title} style={{ marginTop: 'var(--s-3)' }}>Questions for each contract</h4>
            {allVars.map((v) => (
              <div key={v.key} className="form-grid">
                <label>Question for {`{{${v.key}}}`}<input value={v.label} onChange={(e) => setVar(v.key, { label: e.target.value })} /></label>
                <label>Usual answer<input value={v.default || ''} onChange={(e) => setVar(v.key, { default: e.target.value })} /></label>
              </div>
            ))}
          </>
        )}
        <label className={r.check}><input type="checkbox" checked={form.is_active} onChange={(e) => set('is_active', e.target.checked)} /> Offer this template for new contracts</label>
        <ErrorNotice message={error} />
        <div className="form-actions"><button className="primary" disabled={busy} aria-busy={busy}>{busy ? 'Saving…' : 'Save template'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
