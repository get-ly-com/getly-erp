import { FormEvent, useCallback, useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import DocsNav from '@/components/DocsNav';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { KIND_LABEL, errorText } from '@/lib/revenue';
import useSubmit from '@/lib/useSubmit';
import r from '@/styles/revenue.module.css';
import type { Clm } from './index';

export default function ContractTemplates() {
  return <AppShell><TemplatesApp /></AppShell>;
}

const STANDARD = ['company', 'counterparty', 'start_date', 'end_date', 'value', 'notice_days', 'renewal_months'];

function TemplatesApp() {
  const canEdit = useAccount()?.canEdit !== false;
  const [data, setData] = useState<Clm | null>(null);
  const [error, setError] = useState('');
  const [tab, setTab] = useState<'templates' | 'clauses'>('templates');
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

  if (error && !data) return <div className="stack"><DocsNav />{head}<div className="card"><EmptyState icon="error" title="This didn’t load" line={error} action={{ label: 'Try again', onClick: load }} /></div></div>;
  if (!data) return <div className="stack"><DocsNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  return (
    <div className="stack">
      <DocsNav />
      {head}
      <div className="tabs" role="tablist">
        <button role="tab" aria-selected={tab === 'templates'} className={tab === 'templates' ? 'active' : ''} onClick={() => setTab('templates')}>Templates</button>
        <button role="tab" aria-selected={tab === 'clauses'} className={tab === 'clauses' ? 'active' : ''} onClick={() => setTab('clauses')}>Clause library</button>
      </div>

      {tab === 'templates' ? (data.templates.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No templates yet" line={data.clauses.length ? 'Pick clauses in the order they should appear.' : 'Add some clauses first, then build a template from them.'}
          action={canEdit ? { label: data.clauses.length ? 'New template' : 'New clause', onClick: () => { if (!data.clauses.length) setTab('clauses'); setEditing({ kind: data.clauses.length ? 'template' : 'clause' }); } } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Template</th><th>Kind</th><th className="num">Clauses</th><th>Term</th><th>Renewal</th><th /></tr></thead>
            <tbody>
              {data.templates.map((t) => (
                <tr key={t.id}>
                  <td><strong>{t.name}</strong>{!t.is_active && <> <span className="badge inactive">Off</span></>}
                    {t.variables.length > 0 && <div className="muted small">Asks for {t.variables.map((v) => v.label || v.key).join(', ')}</div>}</td>
                  <td>{KIND_LABEL[t.kind]}</td>
                  <td className="num">{t.clause_ids.length}</td>
                  <td>{t.term_months ? `${t.term_months} months` : 'Open-ended'}<div className="muted small">{t.notice_days} days notice</div></td>
                  <td>{t.auto_renew ? `Renews for ${t.renewal_months} months` : 'Does not renew'}</td>
                  <td>{canEdit && <button className="small" onClick={() => setEditing({ kind: 'template', row: t })}>Edit</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )) : (data.clauses.length === 0 ? (
        <div className="card"><EmptyState icon="docs" title="No clauses yet" line="Start with the ones every contract has: term, payment, confidentiality and governing law."
          action={canEdit ? { label: 'New clause', onClick: () => setEditing({ kind: 'clause' }) } : undefined} /></div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead><tr><th>Clause</th><th>Category</th><th>Text</th><th className="num">Used in</th><th /></tr></thead>
            <tbody>
              {data.clauses.map((c) => (
                <tr key={c.id}>
                  <td><strong>{c.title}</strong>{!c.is_active && <> <span className="badge inactive">Off</span></>}</td>
                  <td>{c.category}</td>
                  <td className="wrap small">{c.body.length > 180 ? `${c.body.slice(0, 180)}…` : c.body}</td>
                  <td className="num">{c.used_in}</td>
                  <td>{canEdit && <button className="small" onClick={() => setEditing({ kind: 'clause', row: c })}>Edit</button>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ))}

      {editing?.kind === 'clause' && <ClauseForm row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
      {editing?.kind === 'template' && <TemplateForm data={data} row={editing.row} onClose={() => setEditing(null)} onSaved={load} />}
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
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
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
              <button type="button" className="small" disabled={i === 0} onClick={() => move(i, -1)} aria-label="Move up">Up</button>
              <button type="button" className="small" disabled={i === clauses.length - 1} onClick={() => move(i, 1)} aria-label="Move down">Down</button>
              <button type="button" className="small danger" onClick={() => setClauses(clauses.filter((x) => x !== id))}>Remove</button></li>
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
        <div className="form-actions"><button className="primary" disabled={busy}>Save template</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
