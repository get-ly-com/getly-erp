import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, Facts, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { WhatsAppTabs } from '@/components/WhatsAppParts';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import type { Overview } from './index';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function WhatsAppTemplates() {
  return <AppShell><TemplatesApp /></AppShell>;
}

type Template = Overview['templates'][number] & { in_use?: boolean };
type Check = { errors: string[]; risks: string[]; variables: number };

function TemplatesApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rows, setRows] = useState<Template[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Template> | null>(null);
  const [peek, setPeek] = useState<any>(null);
  const { busy, run } = useSubmit();
  const [q, setQ] = useState('');
  const [kind, setKind] = useState<'all' | 'marketing' | 'utility' | 'risk'>('all');

  const load = useCallback(async () => {
    try { setRows((await rpc<Overview>('marketing', 'wa_overview')).templates as Template[]); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const remove = (t: Template) => run(async () => {
    if (!(await confirmDialog(`Remove ${t.name}?`))) return;
    try { await rpc('marketing', 'wa_delete_template', { p_id: t.id }); toast.success('Template removed'); load(); } catch (err: any) { toast.error('Couldn’t remove it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="WhatsApp templates" line="WhatsApp only lets a business start a conversation with a template Meta has approved. Create it in WhatsApp Manager, then add the same name, language and text here.">
      {canEdit && <button className="primary" onClick={() => setEditing({ category: 'marketing', language: 'en' })}>Add template</button>}
    </PageHead>
  );
  const top = <><MarketingNav /><WhatsAppTabs />{head}</>;
  if (error) return <div className="stack">{top}<ErrorNotice title="Templates didn’t load" message={error} onRetry={load} /></div>;
  if (!rows) return <div className="stack" aria-busy="true">{top}<SkeletonTable rows={3} columns={4} /></div>;
  const term = q.trim().toLowerCase();
  const matches = rows.filter((t) => !term || `${t.name} ${t.body} ${t.language}`.toLowerCase().includes(term));
  const inView = (t: Template, v: typeof kind) => v === 'all' || (v === 'risk' ? t.risks.length > 0 : t.category === v);
  const shown = matches.filter((t) => inView(t, kind));
  const risky = rows.filter((t) => t.category === 'utility' && t.risks.length > 0);

  return (
    <div className="stack">
      {top}
      {rows.length === 0 ? (
        <div className="card"><EmptyState icon="social" title="No templates yet" line="Meta’s sample template is hello_world, language en_US, with the text “Hello World”."
          action={canEdit ? { label: 'Add template', onClick: () => setEditing({ category: 'marketing', language: 'en_US', name: 'hello_world', body: 'Hello World' }) } : undefined} /></div>
      ) : (<>
        {risky.length > 0 && (
          <section className="card" aria-labelledby="wt-next">
            <h2 id="wt-next" className={m.title}>Needs your attention</h2>
            <ul className={m.attention}>
              {risky.map((t) => <li key={t.id}><span><span className="badge warn">May cost more</span> <strong>{t.name}</strong> is a utility template but reads as promotional (“{t.risks.join('”, “')}”), so Meta may bill it as marketing.</span>
                {canEdit && <button type="button" className="ghost" onClick={() => setEditing(t)}>Edit<span className="sr-only"> {t.name}</span></button>}</li>)}
            </ul>
          </section>
        )}
        <div className={m.toolbar}>
          <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by name or text" aria-label="Search templates" />
          <Segmented label="Filter templates" value={kind} onChange={setKind} options={[
            { value: 'all', label: `All ${matches.length}` }, { value: 'marketing', label: `Marketing ${matches.filter((t) => inView(t, 'marketing')).length}` },
            { value: 'utility', label: `Utility ${matches.filter((t) => inView(t, 'utility')).length}` }, { value: 'risk', label: `May cost more ${matches.filter((t) => inView(t, 'risk')).length}` }]} />
        </div>
        <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'template' : 'templates'} shown</p>
        {shown.length === 0 ? <div className="card"><EmptyState compact icon="social" title="No templates match" action={{ label: 'Clear filters', onClick: () => { setQ(''); setKind('all'); } }} /></div> : (
        <div className="card table-wrap">
          <table>
            <caption className="sr-only">WhatsApp templates</caption>
            <thead><tr><th scope="col">Name</th><th scope="col" className={m.hideSm}>Language</th><th scope="col">Kind</th><th scope="col" className={m.hideSm}>Text</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>
              {shown.map((t) => (
                <tr key={t.id} {...rowOpener(() => setPeek(t))} tabIndex={0} aria-label={`Open ${t.name}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(t); } }}>
                  <td><strong>{t.name}</strong></td>
                  <td className={m.hideSm}>{t.language}</td>
                  <td>{t.category === 'utility' ? 'Utility' : 'Marketing'}
                    {t.risks.length > 0 && <div className="small" style={{ color: 'var(--warn)' }}><strong>!</strong> May be billed as marketing</div>}</td>
                  <td className={`wrap small ${m.hideSm}`}>{t.body}</td>
                  <td className="num">{canEdit && <>
                    <button className="small" onClick={(e) => { e.stopPropagation(); setEditing(t); }} disabled={busy} aria-label={`Edit ${t.name}`}>Edit</button>{' '}
                    {!t.in_use && <button className="small" onClick={(e) => { e.stopPropagation(); remove(t); }} disabled={busy} aria-label={`Remove ${t.name}`}>Remove</button>}
                  </>}</td>
                </tr>
              ))}
            </tbody>
          </table>
          <Drawer open={!!peek} title={peek?.name} subtitle={peek?.language} onClose={() => setPeek(null)}
            footer={peek && canEdit ? <button className="primary" onClick={() => { setEditing(peek); setPeek(null); }} disabled={busy}>Edit template</button> : undefined}>
            {peek && <>
              <Facts items={[
                ['Language', peek.language],
                ['Kind', peek.category === 'utility' ? 'Utility' : 'Marketing'],
                ['In use', peek.in_use ? 'Yes' : 'No'],
                ['Note', peek.risks.length > 0 ? 'May be billed as marketing' : null],
              ]} />
              <p className="wrap">{peek.body}</p>
            </>}
          </Drawer>
        </div>
        )}
      </>)}
      {editing && <TemplateForm start={editing} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); load(); }} />}
    </div>
  );
}

function TemplateForm({ start, onClose, onSaved }: { start: Partial<Template>; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ name: start.name || '', language: start.language || 'en', category: start.category || 'marketing', body: start.body || '' });
  const [check, setCheck] = useState<Check | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (!form.body.trim()) { setCheck(null); return undefined; }
    const timer = setTimeout(() => {
      rpc<Check>('marketing', 'wa_check_template', { p_category: form.category, p_body: form.body }).then(setCheck).catch(() => setCheck(null));
    }, 350);
    return () => clearTimeout(timer);
  }, [form.body, form.category]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'wa_save_template', { p_id: start.id || null, p_name: form.name.trim(), p_language: form.language.trim(), p_category: form.category, p_body: form.body });
        toast.success('Template saved');
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <Modal title={start.id ? 'Edit template' : 'Add template'} onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset className={m.fields} disabled={busy}>
          <label>Name in WhatsApp Manager<input value={form.name} required maxLength={512} placeholder="spring_offer" onChange={(e) => setForm({ ...form, name: e.target.value })} />
            <span className={m.hint}>Lowercase letters, numbers and underscores, exactly as Meta shows it.</span></label>
          <label>Language code<input value={form.language} required maxLength={6} placeholder="en or en_US" onChange={(e) => setForm({ ...form, language: e.target.value })} />
            <span className={m.hint}>Must match Meta exactly: hello_world is en_US, not en.</span></label>
          <label>Kind
            <select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })}>
              <option value="marketing">Marketing (offers, news, reminders to buy)</option>
              <option value="utility">Utility (order updates, receipts, appointments)</option>
            </select>
          </label>
          <label>Text<textarea rows={5} required maxLength={1024} value={form.body} placeholder="Hi {{1}}, our spring range is in. Reply STOP to opt out." onChange={(e) => setForm({ ...form, body: e.target.value })} />
            <span className={m.hint}>Use {'{{1}}'}, {'{{2}}'} for the parts you fill in per campaign.</span></label>
          {check && check.errors.map((x) => <ErrorNotice key={x} message={x} />)}
          {check && check.risks.length > 0 && (
            <p className="notice small">Utility templates are cheaper, but Meta can reclassify one as marketing (and bill it that way) when it reads as promotional. These words might trigger that: {check.risks.join(', ')}.</p>
          )}
        </fieldset>
        {problem && <div role="alert"><ErrorNotice message={problem} /></div>}
        <div className="form-actions">
          <button type="button" onClick={onClose}>Cancel</button>
          <button className="primary" disabled={busy || !!check?.errors.length} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button>
        </div>
      </form>
    </Modal>
  );
}
