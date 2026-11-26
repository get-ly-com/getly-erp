import ErrorNotice from '@/components/ErrorNotice';
import { useRouter } from 'next/router';
import { FormEvent, useEffect, useState } from 'react';
import { SkeletonText } from '@/components/Skeleton';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import { GovPage, Loading, Meter, Person, PersonSelect, Pill, Stat, confirmDelete, day, todayIso, useRpc, when, openRow, ListFilter, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Policies() {
  return <AppShell><PoliciesApp /></AppShell>;
}

type Policy = {
  id: string; title: string; category: string; owner_id: string | null; owner: string | null; status: string; current_version: number;
  requires_ack: boolean; review_on: string | null; updated_at: string; has_draft: boolean; published_at: string | null;
  needed: number; signed: number; mine: boolean | null;
};
type Data = { policies: Policy[]; people: Person[] };
type Detail = {
  draft_body: string | null;
  versions: { version: number; body: string; change_note: string; published_by: string | null; published_at: string; signed: number }[];
  signoff: { employee_id: string | null; user_id: string | null; name: string; signed_at: string | null; method: string | null }[];
};

const CATEGORY: Record<string, string> = {
  security: 'Security', privacy: 'Privacy', it: 'IT', hr: 'People', finance: 'Finance', conduct: 'Conduct', health_safety: 'Health and safety', other: 'Other'
};
type View = 'all' | 'mine' | 'review' | 'draft';
const TITLE = 'Policies';
const LINE = 'Your rules in one place, with every version kept. Staff read and sign each new version, in the app or recorded by a manager.';

function PoliciesApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Data>('policies');
  const [openId, setOpenId] = useState<string | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('all');
  const [editing, setEditing] = useState<Policy | 'new' | null>(null);

  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
  }, [router.query.id]);

  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;
  const published = data.policies.filter((p) => p.status === 'published');
  const needed = published.reduce((a, p) => a + Number(p.needed), 0);
  const signed = published.reduce((a, p) => a + Number(p.signed), 0);
  const mine = published.filter((p) => p.mine === false);
  const reviewDue = published.filter((p) => p.review_on && p.review_on <= todayIso());
  const matching = data.policies.filter((p) => hasText(q, p.title, p.owner, CATEGORY[p.category]));
  const inView = (p: Policy, v: View) => v === 'all' || (v === 'mine' ? p.status === 'published' && p.mine === false : v === 'review' ? p.status === 'published' && !!p.review_on && p.review_on <= todayIso() : p.status === v);
  const shownPolicies = matching.filter((p) => inView(p, view));
  const viewCount = (v: View) => matching.filter((p) => inView(p, v)).length;
  const open = data.policies.find((p) => p.id === openId) || null;

  return (
    <GovPage title={TITLE} line={LINE} actions={canEdit ? <button className="primary" onClick={() => setEditing('new')}>New policy</button> : undefined}>
      <div className="stats">
        <Stat label="Published" value={published.length} note={`${data.policies.filter((p) => p.status === 'draft').length} in draft`} />
        <Stat label="Signed" value={needed ? `${Math.round((signed / needed) * 100)}%` : '-'} tone={needed && signed / needed >= 0.95 ? 'good' : needed ? 'warn' : undefined} note={`${signed} of ${needed} sign-offs on current versions`} />
        <Stat label="Waiting for you" value={mine.length} tone={mine.length ? 'warn' : 'good'} note={mine.length ? 'Open a policy to read and sign it' : 'You have signed everything'} />
        <Stat label="Due for review" value={reviewDue.length} tone={reviewDue.length ? 'warn' : 'good'} note="Each policy is reviewed once a year" />
      </div>

      <div className="card table-wrap">
        {data.policies.length === 0 ? (
          <EmptyState icon="docs" title="No policies yet" line="Start with an information security policy and a code of conduct. Publish them and ask staff to sign." action={canEdit ? { label: 'New policy', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
          <ListFilter<View> q={q} onQ={setQ} placeholder="Search policies" value={view} onChange={setView} shown={shownPolicies.length} noun="policies"
            options={[{ value: 'all', label: `All (${viewCount('all')})` }, { value: 'mine', label: `For you to sign (${viewCount('mine')})` }, { value: 'review', label: `Review due (${viewCount('review')})` }, { value: 'draft', label: `Draft (${viewCount('draft')})` }]} />
          {shownPolicies.length === 0 ? <EmptyState compact icon="docs" title="No policies match" line="Try another search or filter." action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /> : (
          <table>
            <thead><tr><th>Policy</th><th>Owner</th><th>Version</th><th>Signed</th><th>Review</th><th>Status</th></tr></thead>
            <tbody>
              {shownPolicies.map((p) => (
                <tr key={p.id} {...openRow(() => setOpenId(p.id))}>
                  <td className="wrap"><strong>{p.title}</strong><div className="muted small">{CATEGORY[p.category]}{p.has_draft && p.current_version > 0 ? ' · draft changes not published' : ''}</div></td>
                  <td>{p.owner || <span className="muted">No owner</span>}</td>
                  <td className="num">{p.current_version || '-'}{p.published_at && <div className="muted small">{day(p.published_at)}</div>}</td>
                  <td style={{ minWidth: 140 }}>
                    {p.status === 'published' && p.requires_ack ? (
                      <><Meter pct={p.needed ? (p.signed / p.needed) * 100 : 0} label="Signed" /><span className="muted small">{p.signed} of {p.needed}{p.mine === false ? ' · not you yet' : ''}</span></>
                    ) : <span className="muted small">{p.requires_ack ? 'After publishing' : 'No sign-off needed'}</span>}
                  </td>
                  <td>{p.review_on ? <span className={p.review_on <= todayIso() ? g.bad : ''}>{day(p.review_on)}</span> : '-'}</td>
                  <td><Pill tone={p.status === 'published' ? 'good' : p.status === 'draft' ? 'info' : 'muted'}>{p.status === 'published' ? 'Published' : p.status === 'draft' ? 'Draft' : 'Retired'}</Pill></td>
                </tr>
              ))}
            </tbody>
          </table>
          )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open?.title || ''} subtitle={open ? `${CATEGORY[open.category]} · ${open.current_version ? `version ${open.current_version}` : 'not published yet'}` : ''} width={640}
        onClose={() => { setOpenId(null); if (router.query.id) router.replace('/dashboard/governance/policies', undefined, { shallow: true }); }}
        footer={open && canEdit ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <PolicyDetail policy={open} isManager={!!account?.isManager} onChanged={reload} />}
      </Drawer>

      {editing && <PolicyForm policy={editing === 'new' ? null : editing} people={data.people} onClose={() => setEditing(null)}
        onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} onDeleted={() => { setEditing(null); setOpenId(null); reload(); }} />}
    </GovPage>
  );
}

function PolicyDetail({ policy, isManager, onChanged }: { policy: Policy; isManager: boolean; onChanged: () => void }) {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const { data, error, reload } = useRpc<Detail>('policy_detail', { p_policy: policy.id }, [policy.id, policy.current_version]);
  const [showVersion, setShowVersion] = useState<number | null>(null);
  const [publishing, setPublishing] = useState(false);
  const { busy, run } = useSubmit();
  const refresh = () => { reload(); onChanged(); };

  const sign = (employee?: string, name?: string) => run(async () => {
    try {
      await rpc('grc', 'acknowledge_policy', { p_policy: policy.id, p_employee: employee || null });
      toast.success(employee ? `Sign-off recorded for ${name}` : 'Thanks, you have signed it');
      refresh();
    } catch (err: any) { toast.error('Couldn’t record it', { detail: err.message }); }
  });

  if (error) return <ErrorNotice message={error} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={4} /></div>;
  const current = data.versions.find((v) => v.version === policy.current_version);
  const shown = data.versions.find((v) => v.version === (showVersion ?? policy.current_version)) || current;
  const draftChanged = data.draft_body !== null && data.draft_body.trim() !== '' && data.draft_body !== current?.body;
  const unsigned = data.signoff.filter((s) => !s.signed_at);

  return (
    <div>
      {policy.status === 'published' && policy.requires_ack && policy.mine === false && (
        <div className={g.section}>
          <p className="notice" style={{ margin: 0 }}>Please read version {policy.current_version} below, then sign it.</p>
          <div><button className="primary always" disabled={busy} onClick={() => sign()}>I have read this and agree</button></div>
        </div>
      )}

      <div className={g.section}>
        <h4>
          {shown ? `Version ${shown.version}${shown.version === policy.current_version ? ' (current)' : ''}` : 'Draft'}
          {data.versions.length > 1 && (
            <select value={showVersion ?? policy.current_version} onChange={(e) => setShowVersion(Number(e.target.value))} aria-label="Show version">
              {data.versions.map((v) => <option key={v.version} value={v.version}>Version {v.version}, {day(v.published_at)}</option>)}
            </select>
          )}
        </h4>
        {shown ? (
          <>
            <span className="muted small">Published {when(shown.published_at)}{shown.published_by ? ` by ${shown.published_by}` : ''}{shown.change_note ? `. ${shown.change_note}` : ''}</span>
            <pre className={g.doc}>{shown.body}</pre>
          </>
        ) : <pre className={g.doc}>{data.draft_body || 'Nothing written yet.'}</pre>}
        {canEdit && (draftChanged || !current) && data.draft_body && (
          <div className={g.actions}><span className="muted small">{current ? 'The draft has changes that aren’t published.' : 'Not published yet.'}</span><button className="primary small" onClick={() => setPublishing(true)}>Publish version {policy.current_version + 1}</button></div>
        )}
      </div>

      {policy.status === 'published' && policy.requires_ack && (
        <div className={g.section}>
          <h4>Sign-off for version {policy.current_version}<span className="muted small">{data.signoff.length - unsigned.length} of {data.signoff.length}</span></h4>
          <ul className={g.list}>
            {data.signoff.map((s, i) => (
              <li key={`${s.employee_id || s.user_id}-${i}`}>
                <div className={g.grow}><strong>{s.name}</strong>{s.signed_at && <span className="muted small">{s.method === 'recorded' ? 'Recorded by a manager' : 'Signed in the app'}, {day(s.signed_at)}</span>}</div>
                {s.signed_at ? <Pill tone="good">Signed</Pill> : isManager && s.employee_id ? <button className="small" disabled={busy} onClick={() => sign(s.employee_id!, s.name)}>Record sign-off</button> : <Pill tone="warn">Not yet</Pill>}
              </li>
            ))}
          </ul>
          {isManager && unsigned.some((s) => s.employee_id) && <span className="muted small">Use Record sign-off for staff who signed on paper or don’t have a login.</span>}
        </div>
      )}

      {publishing && <PublishForm policy={policy} onClose={() => setPublishing(false)} onDone={() => { setPublishing(false); setShowVersion(null); refresh(); }} />}
    </div>
  );
}

function PublishForm({ policy, onClose, onDone }: { policy: Policy; onClose: () => void; onDone: () => void }) {
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const v = await rpc<number>('grc', 'publish_policy', { p_policy: policy.id, p_note: note });
        toast.success(`Version ${v} published`, { detail: policy.requires_ack ? 'Everyone is asked to sign the new version.' : undefined });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Publish ${policy.title}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>What changed<input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder={policy.current_version ? 'For example: added two-step sign-in' : 'First version'} /></label>
        {policy.requires_ack && <p className="muted small" style={{ margin: 0 }}>Staff will need to sign this version, even if they signed the last one.</p>}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Publish</button></div>
      </form>
    </Modal>
  );
}

function PolicyForm({ policy, people, onClose, onSaved, onDeleted }: { policy: Policy | null; people: Person[]; onClose: () => void; onSaved: (id: string) => void; onDeleted: () => void }) {
  const account = useAccount();
  const [form, setForm] = useState({
    title: policy?.title || '', category: policy?.category || 'security', owner_id: policy?.owner_id || people.find((p) => p.is_me)?.id || '',
    review_on: policy?.review_on || '', requires_ack: policy?.requires_ack ?? true, status: policy?.status || 'draft'
  });
  const [body, setBody] = useState<string | null>(policy ? null : '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    if (policy) rpc<Detail>('grc', 'policy_detail', { p_policy: policy.id }).then((d) => setBody(d.draft_body || '')).catch((err) => setError(err.message));
  }, [policy]);

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('grc', 'save_policy', { p_id: policy?.id || null, p_data: { ...form, draft_body: body ?? undefined } });
        toast.success(policy ? 'Saved' : 'Draft saved', { detail: 'Publish it from the policy when it is ready.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };
  const remove = () => {
    if (!policy || !confirmDelete(`${policy.title} and all its versions and sign-offs`)) return;
    run(async () => {
      try { await rpc('grc', 'delete_record', { p_kind: 'policy', p_id: policy.id }); toast.success('Policy deleted'); onDeleted(); } catch (err: any) { setError(err.message); }
    });
  };
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));

  return (
    <Modal title={policy ? 'Edit policy' : 'New policy'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} /></label>
        <div className="form-grid">
          <label>Category<select value={form.category} onChange={(e) => set('category', e.target.value)}>{Object.entries(CATEGORY).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Next review<input type="date" value={form.review_on} onChange={(e) => set('review_on', e.target.value)} /></label>
          {policy && policy.current_version > 0 && <label>Status<select value={form.status} onChange={(e) => set('status', e.target.value)}><option value="published">Published</option><option value="retired">Retired</option></select></label>}
        </div>
        <label className={g.check}><input type="checkbox" checked={form.requires_ack} onChange={(e) => set('requires_ack', e.target.checked)} /> Staff must read and sign it</label>
        <label>Text{policy && policy.current_version > 0 ? ' (changes become the next version when you publish)' : ''}
          {body === null ? <span role="status" aria-label="Loading"><SkeletonText lines={8} /></span> : <textarea style={{ minHeight: 260 }} maxLength={100000} value={body} onChange={(e) => setBody(e.target.value)} />}
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          {policy && account?.isManager && <button type="button" className="danger" disabled={busy} onClick={remove} style={{ marginRight: 'auto' }}>Delete</button>}
          <button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy || body === null}>Save</button>
        </div>
      </form>
    </Modal>
  );
}
