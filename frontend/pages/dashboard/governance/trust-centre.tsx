import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { GovPage, ListFilter, Loading, Person, PersonSelect, Pill, Stat, Tabs, confirmDelete, day, hasText, openRow, todayIso, useRpc } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Trust centre: a public page per company (/trust-centre/<token>) that shows only the items and answers the
// company publishes. Answer bank: approved answers for customers' security questionnaires, with matching for a
// pasted list of questions. Server side: grc.trust_centre_admin and friends in migration 922e.
export default function TrustCentre() {
  return <AppShell><TrustApp /></AppShell>;
}

type Section = 'certification' | 'security' | 'privacy' | 'policy' | 'subprocessor' | 'document';
type Item = {
  id: string; section: Section; title: string; body: string; badge: string; valid_until: string | null; link_url: string;
  policy_id: string | null; policy: string | null; policy_version: number | null; published: boolean; position: number; expired: boolean;
};
type Answer = {
  id: string; category: string; question: string; answer: string; internal_notes: string; tags: string[]; owner_id: string | null; owner: string | null;
  reviewed_on: string; review_months: number; review_due: string; needs_review: boolean; published: boolean; updated_at: string;
};
type Centre = { exists: boolean; token: string | null; published: boolean; title: string; intro: string; contact_email: string; show_answers: boolean; published_at: string | null };
type Data = {
  can_manage: boolean; can_edit: boolean; company: string; centre: Centre | null; items: Item[]; answers: Answer[];
  policies: { id: string; title: string; version: number; status: string }[]; people: Person[];
};
type Match = { question: string; matches: { id: string; question: string; answer: string; category: string; score: number; needs_review: boolean }[] };

const SECTION: Record<Section, string> = {
  certification: 'Certifications and audits', security: 'Security practices', privacy: 'Privacy', policy: 'Policies', subprocessor: 'Subprocessors', document: 'Documents'
};
const CATEGORY: Record<string, string> = {
  security: 'Security', privacy: 'Privacy', compliance: 'Compliance', infrastructure: 'Hosting and infrastructure', people: 'People and training', legal: 'Legal', other: 'Other'
};
const TITLE = 'Trust centre';
const LINE = 'Publish a security page for customers, and keep approved answers ready for their security questionnaires.';
type TabId = 'page' | 'answers' | 'match';

function TrustApp() {
  const { data, error, reload } = useRpc<Data>('trust_centre_admin');
  const [tab, setTab] = useState<TabId>('page');
  const [editingItem, setEditingItem] = useState<Item | 'new' | null>(null);
  const [editingAnswer, setEditingAnswer] = useState<Answer | 'new' | null>(null);
  const [settings, setSettings] = useState(false);
  const [q, setQ] = useState('');
  const [cat, setCat] = useState('all');

  useEffect(() => { if (data && !data.can_manage && tab === 'page') setTab('answers'); }, [data, tab]);
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const c = data.centre;
  const url = c?.token && typeof window !== 'undefined' ? `${window.location.origin}/trust-centre/${c.token}` : '';
  const answers = data.answers.filter((a) => (cat === 'all' || a.category === cat) && hasText(q, a.question, a.answer, ...a.tags));
  const due = data.answers.filter((a) => a.needs_review).length;
  const copy = (text: string, what: string) => { navigator.clipboard?.writeText(text).then(() => toast.success(`${what} copied`), () => toast.error('Couldn’t copy')); };

  return (
    <GovPage title={TITLE} line={LINE} actions={<>
      {tab === 'page' && data.can_manage && <button className="primary" onClick={() => setEditingItem('new')}>Add item</button>}
      {tab === 'answers' && data.can_edit && <button className="primary" onClick={() => setEditingAnswer('new')}>Add answer</button>}
    </>}>
      <div className="stats">
        {data.can_manage && <Stat label="Public page" value={c?.published ? 'Live' : 'Off'} tone={c?.published ? 'good' : undefined}
          note={c?.published ? `Since ${day(c.published_at)}` : 'Nothing is public until you switch it on'} />}
        {data.can_manage && <Stat label="Published items" value={data.items.filter((i) => i.published && !i.expired).length} note={`${data.items.length} written`} />}
        <Stat label="Approved answers" value={data.answers.length} note={`${data.answers.filter((a) => a.published).length} shown on the trust centre`} />
        <Stat label="Answers to review" value={due} tone={due ? 'warn' : 'good'} note="Past their review date" />
      </div>
      <Tabs<TabId> value={tab} onChange={setTab} options={[
        ...(data.can_manage ? [{ id: 'page' as TabId, label: 'Public page' }] : []),
        { id: 'answers', label: `Answer bank (${data.answers.length})` }, { id: 'match', label: 'Answer a questionnaire' }]} />

      {tab === 'page' && data.can_manage && (
        <>
          <div className="card">
            <div className={g.section}>
              <h4>{c?.published ? 'Your trust centre is live' : 'Your trust centre is off'}<Pill tone={c?.published ? 'good' : 'muted'}>{c?.published ? 'Live' : 'Off'}</Pill></h4>
              {url ? (
                <div className={g.actions} style={{ alignItems: 'center' }}>
                  <code className="small" style={{ wordBreak: 'break-all' }}>{url}</code>
                  <button className="small" onClick={() => copy(url, 'Link')}>Copy link</button>
                  {c?.published && <a className="button small" href={url} target="_blank" rel="noreferrer">Open</a>}
                </div>
              ) : <p className="muted small" style={{ margin: 0 }}>Save the settings to get your private link.</p>}
              <p className="muted small">Only items and answers marked as published show. Anyone with the link can see the page.</p>
              <div className={g.actions}><button className="small" onClick={() => setSettings(true)}>Page settings</button></div>
            </div>
          </div>
          <div className="card table-wrap">
            {data.items.length === 0 ? (
              <EmptyState icon="shield" title="Nothing written yet" line="Add your certifications, how you protect data, your subprocessors and the policies you share."
                action={{ label: 'Add item', onClick: () => setEditingItem('new') }} />
            ) : (
              <table>
                <thead><tr><th>Item</th><th>Section</th><th>Valid until</th><th>Public</th></tr></thead>
                <tbody>
                  {data.items.map((i) => (
                    <tr key={i.id} {...openRow(() => setEditingItem(i))}>
                      <td className="wrap"><strong>{i.title}</strong>{i.badge && <div className="muted small">{i.badge}</div>}</td>
                      <td>{SECTION[i.section]}</td>
                      <td className={i.expired ? g.bad : ''}>{i.valid_until ? day(i.valid_until) : '-'}{i.expired ? ' (hidden, expired)' : ''}</td>
                      <td><Pill tone={i.published ? 'good' : 'muted'}>{i.published ? 'Published' : 'Private'}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </div>
        </>
      )}

      {tab === 'answers' && (
        <div className="card table-wrap">
          {data.answers.length === 0 ? (
            <EmptyState icon="check" title="No answers yet" line="Save the answers your team gives in security questionnaires so the next one takes minutes."
              action={data.can_edit ? { label: 'Add answer', onClick: () => setEditingAnswer('new') } : undefined} />
          ) : (
            <>
              <ListFilter<string> q={q} onQ={setQ} placeholder="Search questions and answers" value={cat} onChange={setCat} shown={answers.length} noun="answers"
                options={[{ value: 'all', label: 'All' }, ...Object.entries(CATEGORY).filter(([k]) => data.answers.some((a) => a.category === k)).map(([k, v]) => ({ value: k, label: v }))]} />
              <table>
                <thead><tr><th>Question</th><th>Category</th><th>Owner</th><th>Review by</th><th>Public</th></tr></thead>
                <tbody>
                  {answers.map((a) => (
                    <tr key={a.id} {...openRow(() => setEditingAnswer(a))}>
                      <td className="wrap"><strong style={{ fontWeight: 500 }}>{a.question}</strong><div className="muted small">{a.answer.slice(0, 140)}{a.answer.length > 140 ? '…' : ''}</div></td>
                      <td>{CATEGORY[a.category]}</td>
                      <td>{a.owner || '-'}</td>
                      <td className={a.needs_review ? g.bad : ''}>{day(a.review_due)}</td>
                      <td>{a.published ? <Pill tone="good">On trust centre</Pill> : <span className="muted small">Internal</span>}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </>
          )}
        </div>
      )}

      {tab === 'match' && <MatchPanel onCopy={copy} />}

      {settings && c !== null && <SettingsForm data={data} onClose={() => setSettings(false)} onSaved={() => { setSettings(false); reload(); }} />}
      {editingItem && <ItemForm item={editingItem === 'new' ? null : editingItem} data={data} onClose={() => setEditingItem(null)} onSaved={() => { setEditingItem(null); reload(); }} />}
      {editingAnswer && <AnswerForm answer={editingAnswer === 'new' ? null : editingAnswer} data={data} onClose={() => setEditingAnswer(null)} onSaved={() => { setEditingAnswer(null); reload(); }} />}
    </GovPage>
  );
}

function MatchPanel({ onCopy }: { onCopy: (text: string, what: string) => void }) {
  const [text, setText] = useState('');
  const [rows, setRows] = useState<Match[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const questions = text.split('\n').map((l) => l.trim()).filter(Boolean);
  const go = () => run(async () => {
    try { setError(''); setRows(await rpc<Match[]>('grc', 'answer_bank_match', { p_questions: questions.slice(0, 300) })); } catch (err: any) { setError(err.message); }
  });
  const found = rows?.filter((r) => r.matches.length > 0).length || 0;
  const all = rows ? rows.map((r) => `${r.question}\n${r.matches[0]?.answer || '(no approved answer yet)'}`).join('\n\n') : '';
  return (
    <div className="card">
      <div className={g.fields}>
        <label>Paste the customer’s questions, one per line
          <textarea rows={8} value={text} onChange={(e) => setText(e.target.value)} placeholder={'Do you encrypt data at rest?\nHow often do you test your backups?'} /></label>
        <div className={g.actions}>
          <button className="primary" disabled={busy || questions.length === 0} onClick={go}>Find answers{questions.length ? ` for ${Math.min(questions.length, 300)}` : ''}</button>
          {rows && rows.length > 0 && <button onClick={() => onCopy(all, 'Answers')}>Copy all</button>}
        </div>
        {error && <ErrorNotice message={error} />}
      </div>
      {rows && (
        <div className={g.section}>
          <h4>Suggested answers<span className="muted small">{found} of {rows.length} matched</span></h4>
          <p className="muted small">Check each answer fits the question before you send it. Answers past their review date are marked.</p>
          <ul className={g.list}>
            {rows.map((r, i) => (
              <li key={i} style={{ display: 'block' }}>
                <strong style={{ fontWeight: 500 }}>{i + 1}. {r.question}</strong>
                {r.matches.length === 0 ? <div className="muted small">No approved answer yet. Add one to the answer bank once you have it.</div> : (
                  <div>
                    <p style={{ whiteSpace: 'pre-wrap', margin: '4px 0' }}>{r.matches[0].answer}</p>
                    <div className={g.actions} style={{ alignItems: 'center' }}>
                      <span className="muted small">{r.matches[0].score}% match with “{r.matches[0].question}”</span>
                      {r.matches[0].needs_review && <Pill tone="warn">Needs review</Pill>}
                      <button className="small" onClick={() => onCopy(r.matches[0].answer, 'Answer')}>Copy</button>
                    </div>
                    {r.matches.length > 1 && (
                      <details><summary className="small">Other close answers ({r.matches.length - 1})</summary>
                        {r.matches.slice(1).map((m) => <p key={m.id} className="small" style={{ whiteSpace: 'pre-wrap' }}><strong>{m.question}</strong> ({m.score}%)<br />{m.answer}</p>)}
                      </details>
                    )}
                  </div>
                )}
              </li>
            ))}
          </ul>
        </div>
      )}
    </div>
  );
}

function SettingsForm({ data, onClose, onSaved }: { data: Data; onClose: () => void; onSaved: () => void }) {
  const c = data.centre!;
  const [form, setForm] = useState({ published: c.published, title: c.title, intro: c.intro, contact_email: c.contact_email, show_answers: c.show_answers });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); await rpc('grc', 'save_trust_centre', { p_data: form }); toast.success(form.published ? 'Trust centre is live' : 'Saved'); onSaved(); }
      catch (err: any) { setError(err.message); }
    });
  };
  const newLink = async () => {
    if (!(await confirmDialog('Make a new link? The old link stops working straight away, so anyone you sent it to will need the new one.'))) return;
    run(async () => {
      try { await rpc('grc', 'trust_centre_new_link', {}); toast.success('New link made'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Trust centre settings" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label className="small"><input type="checkbox" checked={form.published} onChange={(e) => set('published', e.target.checked)} /> Show the public page</label>
        <div className="form-grid">
          <label>Name on the page<input maxLength={120} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder={data.company} /></label>
          <label>Security contact email<input type="email" maxLength={254} required={form.published} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} placeholder="security@yourcompany.com" /></label>
        </div>
        <label>Introduction<textarea rows={4} maxLength={4000} value={form.intro} onChange={(e) => set('intro', e.target.value)} placeholder="How you look after customer data, in two or three sentences" /></label>
        <label className="small"><input type="checkbox" checked={form.show_answers} onChange={(e) => set('show_answers', e.target.checked)} /> Show published answers as questions and answers</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {c.exists && <button type="button" disabled={busy} onClick={newLink} style={{ marginRight: 'auto' }}>Make a new link</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function ItemForm({ item, data, onClose, onSaved }: { item: Item | null; data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({
    section: item?.section || 'certification' as Section, title: item?.title || '', body: item?.body || '', badge: item?.badge || '',
    valid_until: item?.valid_until || '', link_url: item?.link_url || '', policy_id: item?.policy_id || '', published: item?.published ?? false
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try { setError(''); await rpc('grc', 'save_trust_item', { p_id: item?.id || null, p_data: form }); toast.success('Saved'); onSaved(); } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!item || !confirmDelete(item.title)) return;
    run(async () => { try { await rpc('grc', 'delete_trust_record', { p_kind: 'item', p_id: item.id }); toast.success('Deleted'); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={item ? 'Edit item' : 'Add item'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <div className="form-grid">
          <label>Section<select value={form.section} onChange={(e) => set('section', e.target.value as Section)}>{Object.entries(SECTION).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <label>Title<input required maxLength={160} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder={form.section === 'subprocessor' ? 'Amazon Web Services, hosting' : 'ISO 27001'} /></label>
          <label>Label<input maxLength={40} value={form.badge} onChange={(e) => set('badge', e.target.value)} placeholder="Certified, In progress, EU" /></label>
          <label>Valid until<input type="date" min={todayIso()} value={form.valid_until} onChange={(e) => set('valid_until', e.target.value)} /></label>
          <label>Link<input type="url" maxLength={500} value={form.link_url} onChange={(e) => set('link_url', e.target.value)} placeholder="https://" /></label>
          {form.section === 'policy' && data.policies.length > 0 && (
            <label>Policy<select value={form.policy_id} onChange={(e) => set('policy_id', e.target.value)}>
              <option value="">Not linked</option>{data.policies.map((p) => <option key={p.id} value={p.id}>{p.title} (version {p.version})</option>)}</select></label>
          )}
        </div>
        {form.policy_id && <span className="muted small">The page shows the policy’s version number only, never its text.</span>}
        <label>Description<textarea rows={4} maxLength={4000} value={form.body} onChange={(e) => set('body', e.target.value)} placeholder="What customers should know. Keep it true and checkable." /></label>
        <label className="small"><input type="checkbox" checked={form.published} onChange={(e) => set('published', e.target.checked)} /> Publish on the trust centre</label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {item && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save</button>
        </div>
      </form>
    </Modal>
  );
}

function AnswerForm({ answer, data, onClose, onSaved }: { answer: Answer | null; data: Data; onClose: () => void; onSaved: () => void }) {
  const me = data.people.find((p) => p.is_me)?.id || '';
  const locked = !!answer?.published && !data.can_manage;
  const readOnly = !data.can_edit || locked;
  const [form, setForm] = useState({
    category: answer?.category || 'security', question: answer?.question || '', answer: answer?.answer || '', internal_notes: answer?.internal_notes || '',
    tags: (answer?.tags || []).join(', '), owner_id: answer?.owner_id || me, reviewed_on: answer?.reviewed_on || todayIso(),
    review_months: String(answer?.review_months || 12), published: answer?.published ?? false
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = <K extends keyof typeof form>(k: K, v: (typeof form)[K]) => setForm((f) => ({ ...f, [k]: v }));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        setError('');
        await rpc('grc', 'save_answer', { p_id: answer?.id || null, p_data: { ...form, tags: form.tags.split(',').map((t) => t.trim()).filter(Boolean) } });
        toast.success('Saved'); onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!answer || !confirmDelete('this answer')) return;
    run(async () => { try { await rpc('grc', 'delete_trust_record', { p_kind: 'answer', p_id: answer.id }); toast.success('Deleted'); onSaved(); } catch (err: any) { setError(err.message); } });
  };
  return (
    <Modal title={answer ? (readOnly ? 'Answer' : 'Edit answer') : 'Add answer'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <fieldset disabled={readOnly} style={{ border: 0, padding: 0, margin: 0, display: 'grid', gap: 12 }}>
          <label>Question<textarea required rows={2} maxLength={1000} value={form.question} onChange={(e) => set('question', e.target.value)} placeholder="Do you encrypt customer data at rest?" /></label>
          <label>Approved answer<textarea required rows={5} maxLength={8000} value={form.answer} onChange={(e) => set('answer', e.target.value)} /></label>
          <div className="form-grid">
            <label>Category<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
            <PersonSelect people={data.people} label="Owner" value={form.owner_id} onChange={(v) => set('owner_id', v)} />
            <label>Last reviewed<input type="date" max={todayIso()} value={form.reviewed_on} onChange={(e) => set('reviewed_on', e.target.value)} /></label>
            <label>Review every<select value={form.review_months} onChange={(e) => set('review_months', e.target.value)}>
              {[3, 6, 12, 24].map((m) => <option key={m} value={m}>{m} months</option>)}</select></label>
          </div>
          <label>Tags<input maxLength={400} value={form.tags} onChange={(e) => set('tags', e.target.value)} placeholder="encryption, backups" /></label>
          <label>Internal notes<textarea rows={2} maxLength={4000} value={form.internal_notes} onChange={(e) => set('internal_notes', e.target.value)} placeholder="Never shown to customers" /></label>
          {data.can_manage && <label className="small"><input type="checkbox" checked={form.published} onChange={(e) => set('published', e.target.checked)} /> Show on the trust centre</label>}
        </fieldset>
        {locked && <span className="muted small">This answer is on the trust centre, so only an owner or admin can change it.</span>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {answer && data.can_manage && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>{readOnly ? 'Close' : 'Cancel'}</button>
          {!readOnly && <button className="primary" disabled={busy}>Save</button>}
        </div>
      </form>
    </Modal>
  );
}
