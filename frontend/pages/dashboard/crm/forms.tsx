import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import CrmNav from '@/components/CrmNav';
import { OwnerField, useTeam } from '@/components/CrmForms';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import NewTag from '@/components/NewTag';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import FieldList from '@/components/forms/FieldList';
import FormPreview from '@/components/forms/FormPreview';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { blankForm, embedSnippet, type WebForm } from '@/lib/webForms';

// Lead forms for the company's own website (migration 8452): build, preview, copy the script tag, see what came in.

type Submission = { id: string; created_at: string; email: string | null; data: Record<string, string | boolean>; contact_id: string | null;
  contact_name: string | null; new_contact: boolean; origin_host: string | null; consent_given: boolean; enrolled: boolean };

export default function Forms() {
  return <AppShell><FormsApp /></AppShell>;
}

function FormsApp() {
  const [forms, setForms] = useState<WebForm[] | null>(null);
  const [error, setError] = useState('');
  const [draft, setDraft] = useState<WebForm | null>(null);
  const [domains, setDomains] = useState('');
  const [sequences, setSequences] = useState<{ id: string; name: string; active: boolean }[]>([]);
  const [subs, setSubs] = useState<{ form: WebForm; rows: Submission[] } | null>(null);
  const members = useTeam();
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setForms(await rpc<WebForm[]>('crm', 'g8452_forms')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { rpc<any[]>('crm', 'list_sequences').then((s) => setSequences(s || [])).catch(() => setSequences([])); }, []);

  const edit = (f: WebForm) => { setDraft({ ...f, fields: f.fields.map((x) => ({ ...x })) }); setDomains(f.allowed_domains.join(', ')); setSubs(null); };
  const set = (patch: Partial<WebForm>) => setDraft((d) => (d ? { ...d, ...patch } : d));

  const save = () => run(async () => {
    if (!draft) return;
    try {
      const payload = { ...draft, allowed_domains: domains.split(/[\s,]+/).map((s) => s.trim()).filter(Boolean) };
      await rpc('crm', 'g8452_save_form', { p_id: draft.id || null, p_form: payload });
      toast.success('Form saved');
      setDraft(null);
      await load();
    } catch (err: any) { toast.error(err.message); }
  });

  const remove = async (f: WebForm) => {
    if (!(await confirmDialog(`Delete the form “${f.name}”? It stops working on your website and its submission list is removed. Contacts it created stay in CRM.`))) return;
    run(async () => {
      try { await rpc('crm', 'g8452_delete_form', { p_id: f.id }); toast.success('Form deleted'); setDraft(null); setSubs(null); await load(); }
      catch (err: any) { toast.error(err.message); }
    });
  };

  const newKey = async (f: WebForm) => {
    if (!(await confirmDialog('Make a new embed code? The old code on your website stops working until you paste the new one.'))) return;
    run(async () => {
      try { await rpc('crm', 'g8452_new_key', { p_id: f.id }); toast.success('New embed code made'); await load(); }
      catch (err: any) { toast.error(err.message); }
    });
  };

  const showSubs = (f: WebForm) => run(async () => {
    try { setSubs({ form: f, rows: await rpc<Submission[]>('crm', 'g8452_submissions', { p_form: f.id }) }); setDraft(null); }
    catch (err: any) { toast.error(err.message); }
  });

  const copy = async (text: string) => {
    try { await navigator.clipboard.writeText(text); toast.success('Embed code copied'); }
    catch { toast.error('Copy didn’t work. Select the code and copy it yourself.'); }
  };

  const head = (
    <div className="page-head"><div>
      <h1><NewTag />Website forms</h1>
      <p className="muted">Build a form, paste one line onto your own website, and every enquiry lands in CRM as a contact with
        the owner you choose. A follow-up sequence can start on its own.</p>
    </div>
    {!draft && <button onClick={() => { setDraft(blankForm()); setDomains(''); setSubs(null); }}>New form</button>}
    </div>
  );
  if (error) return <div className="stack"><CrmNav />{head}<ErrorNotice title="Forms didn’t load" message={error} onRetry={load} /></div>;
  if (!forms) return <div className="stack"><CrmNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  const origin = typeof window !== 'undefined' ? window.location.origin : '';
  return (
    <div className="stack">
      <CrmNav />
      {head}

      {draft && (
        <section className="card stack">
          <h2>{draft.id ? `Edit “${draft.name}”` : 'New form'}</h2>
          <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(320px, 1fr))', gap: 24 }}>
            <div className="stack">
              <label>Form name <input value={draft.name} maxLength={120} onChange={(e) => set({ name: e.target.value })} placeholder="e.g. Contact us" /></label>
              <FieldList fields={draft.fields} onChange={(fields) => set({ fields })} />
              <label>Button text <input value={draft.submit_label} maxLength={40} onChange={(e) => set({ submit_label: e.target.value })} /></label>
              <label>Thank-you message <textarea value={draft.thanks_message} maxLength={1000} rows={2} onChange={(e) => set({ thanks_message: e.target.value })} /></label>
              <label>Or send visitors to a thank-you page (optional)
                <input value={draft.redirect_url || ''} maxLength={500} placeholder="https://www.example.com/thank-you"
                  onChange={(e) => set({ redirect_url: e.target.value || null })} />
              </label>
              <OwnerField value={draft.owner_id || ''} members={members} empty="Share out automatically" onChange={(v) => set({ owner_id: v || null })} />
              <label>Start a sequence (optional){' '}
                <select value={draft.sequence_id || ''} onChange={(e) => set({ sequence_id: e.target.value || null })}>
                  <option value="">None</option>
                  {sequences.map((s) => <option key={s.id} value={s.id}>{s.name}{s.active ? '' : ' (off)'}</option>)}
                </select>
              </label>
              <label>Your websites
                <input value={domains} onChange={(e) => setDomains(e.target.value)} placeholder="example.com, shop.example.com" />
                <span className="muted small">The form only works on these sites. “example.com” also covers “www.example.com”.</span>
              </label>
              <label className="row" style={{ gap: 8 }}>
                <input type="checkbox" checked={draft.active} onChange={(e) => set({ active: e.target.checked })} /> Form is on
              </label>
              <div className="row" style={{ gap: 8 }}>
                <button onClick={save} disabled={busy || !draft.name.trim()}>Save form</button>
                <button className="secondary" onClick={() => setDraft(null)} disabled={busy}>Cancel</button>
              </div>
            </div>
            <div className="stack">
              <h3>Preview</h3>
              <FormPreview form={draft} />
              {draft.form_key && (
                <EmbedBox code={embedSnippet(origin, draft.form_key)} onCopy={copy} />
              )}
              {!draft.form_key && <p className="muted small">Save the form to get its embed code.</p>}
            </div>
          </div>
        </section>
      )}

      {forms.length === 0 && !draft ? (
        <EmptyState title="No website forms yet" line="Create a form, then paste its one-line code onto your website." />
      ) : forms.length > 0 && (
        <div className="table-wrap"><table>
          <thead><tr><th>Form</th><th>Status</th><th>Websites</th><th className="num">Submissions</th><th className="num">Last 30 days</th><th>Last one</th><th /></tr></thead>
          <tbody>{forms.map((f) => (
            <tr key={f.id}>
              <td><button className="link" onClick={() => edit(f)}>{f.name}</button></td>
              <td><span className={`badge ${f.active ? 'success' : 'pending'}`}>{f.active ? 'On' : 'Off'}</span></td>
              <td>{f.allowed_domains.length ? f.allowed_domains.join(', ') : <span className="text-danger">None yet: add your website</span>}</td>
              <td className="num">{f.submissions || 0}</td>
              <td className="num">{f.last_30_days || 0}</td>
              <td>{f.last_submission ? formatDate(f.last_submission) : <span className="muted">Never</span>}</td>
              <td style={{ whiteSpace: 'nowrap' }}>
                <button className="secondary small" disabled={busy} onClick={() => f.form_key && copy(embedSnippet(origin, f.form_key))}>Copy embed code</button>{' '}
                <button className="secondary small" disabled={busy} onClick={() => showSubs(f)}>Submissions</button>{' '}
                <button className="secondary small" disabled={busy} onClick={() => newKey(f)}>New code</button>{' '}
                <button className="secondary small" disabled={busy} onClick={() => remove(f)}>Delete</button>
              </td>
            </tr>
          ))}</tbody>
        </table></div>
      )}

      {subs && (
        <section className="stack">
          <h2>Submissions to “{subs.form.name}”</h2>
          {subs.rows.length === 0 ? <EmptyState title="Nothing yet" line="Submissions from your website will show here." /> : (
            <div className="table-wrap"><table>
              <thead><tr><th>When</th><th>Contact</th><th>Answers</th><th>Website</th><th>Consent</th><th>Sequence</th></tr></thead>
              <tbody>{subs.rows.map((s) => (
                <tr key={s.id}>
                  <td>{formatDate(s.created_at)}</td>
                  <td>{s.contact_id ? <Link href={`/dashboard/crm/contact/${s.contact_id}`}>{s.contact_name || s.email || 'Contact'}</Link> : (s.email || '—')}
                    {s.new_contact && <div className="muted small">New contact</div>}</td>
                  <td className="small">{subs.form.fields.filter((f) => s.data[f.key] !== undefined).map((f) => (
                    <div key={f.key}><strong>{f.label}:</strong> {s.data[f.key] === true ? 'Yes' : String(s.data[f.key])}</div>
                  ))}</td>
                  <td>{s.origin_host || '—'}</td>
                  <td>{s.consent_given ? 'Given' : '—'}</td>
                  <td>{s.enrolled ? 'Started' : '—'}</td>
                </tr>
              ))}</tbody>
            </table></div>
          )}
        </section>
      )}
    </div>
  );
}

function EmbedBox({ code, onCopy }: { code: string; onCopy: (code: string) => void }) {
  return (
    <div className="stack">
      <h3>Embed code</h3>
      <p className="muted small">Paste this where the form should appear on your website.</p>
      <textarea readOnly value={code} rows={3} onFocus={(e) => e.currentTarget.select()} style={{ fontFamily: 'monospace', fontSize: 13 }} />
      <div><button className="secondary" onClick={() => onCopy(code)}>Copy embed code</button></div>
    </div>
  );
}
