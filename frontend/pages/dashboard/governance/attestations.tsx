import ErrorNotice from '@/components/ErrorNotice';
import Link from 'next/link';
import { FormEvent, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import { Card, GovPage, Loading, Meter, Pill, Stat, confirmDelete, day, when, useRpc } from '@/components/GovKit';
import type { Person } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Attestations() {
  return <AppShell><AttestationsApp /></AppShell>;
}

type Answer = 'pending' | 'confirmed' | 'exception';
type Mine = { id: string; title: string; statement: string; period: string; due_on: string | null; answer: Answer; comment: string; answered_at: string | null };
type Campaign = {
  id: string; title: string; statement: string; period: string; due_on: string | null; control: string | null;
  asked: number; confirmed: number; exceptions: number; late: number;
  responses: { user_id: string; name: string; answer: Answer; comment: string; answered_at: string | null }[];
};
type Data = { can_manage: boolean; people: Person[]; controls: { id: string; title: string }[]; mine: Mine[]; campaigns: Campaign[] };

const ANSWER: Record<Answer, { label: string; tone: 'good' | 'warn' | 'bad' }> = {
  pending: { label: 'Waiting', tone: 'warn' }, confirmed: { label: 'Confirmed', tone: 'good' }, exception: { label: 'Exception', tone: 'bad' }
};
const TITLE = 'Attestations';
const LINE = 'Ask people to confirm a statement in writing, such as “the controls in my area worked this quarter”, and keep their answer. Policy read-and-accept lives on the Policies screen.';

function AttestationsApp() {
  const { data, error, reload } = useRpc<Data>('at8351_list');
  const [adding, setAdding] = useState(false);
  const [answering, setAnswering] = useState<Mine | null>(null);
  const { busy, run } = useSubmit();
  if (!data) return <Loading title={TITLE} line={LINE} error={error} onRetry={reload} />;

  const waiting = data.mine.filter((m) => m.answer === 'pending');
  const remove = async (c: Campaign) => {
    if (!(await confirmDelete(c.title))) return;
    run(async () => {
      try { await rpc('grc', 'at8351_delete', { p_id: c.id }); toast.success('Deleted'); reload(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  return (
    <GovPage title={TITLE} line={LINE} actions={data.can_manage ? <button className="primary" onClick={() => setAdding(true)}>Ask for an attestation</button> : undefined}>
      <div className="stats">
        <Stat label="Waiting for you" value={waiting.length} tone={waiting.length ? 'warn' : 'good'} />
        {data.can_manage && <Stat label="Open requests" value={data.campaigns.filter((c) => c.confirmed + c.exceptions < c.asked).length} />}
        {data.can_manage && <Stat label="Exceptions raised" value={data.campaigns.reduce((s, c) => s + c.exceptions, 0)} tone={data.campaigns.some((c) => c.exceptions) ? 'bad' : undefined} />}
        {data.can_manage && <Stat label="Late answers" value={data.campaigns.reduce((s, c) => s + c.late, 0)} tone={data.campaigns.some((c) => c.late) ? 'bad' : undefined} />}
      </div>

      <Card title="Asked of you" aside={`${data.mine.length}`}>
        {data.mine.length === 0 ? <p className="muted">Nobody has asked you to confirm anything.</p> : (
          <ul className={g.list}>
            {data.mine.map((m) => (
              <li key={m.id}>
                <div className={g.grow}>
                  <strong>{m.title}</strong>
                  <span className="small">{m.statement}</span>
                  <span className="muted small">{[m.period, m.due_on && `due ${day(m.due_on)}`, m.answered_at && `answered ${when(m.answered_at)}`].filter(Boolean).join(' · ')}</span>
                  {m.comment && <span className="small">Your note: {m.comment}</span>}
                </div>
                <span className={g.actions}>
                  <Pill tone={ANSWER[m.answer].tone}>{ANSWER[m.answer].label}</Pill>
                  {m.answer === 'pending' && <button className="small primary" onClick={() => setAnswering(m)}>Answer</button>}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Card>

      {data.can_manage && (data.campaigns.length === 0 ? (
        <div className="card"><EmptyState icon="shield" title="No attestations asked yet" line="Ask control owners to confirm their controls worked, or staff to confirm they have no conflicts, and keep a signed record." action={{ label: 'Ask for an attestation', onClick: () => setAdding(true) }} /></div>
      ) : data.campaigns.map((c) => {
        const answered = c.confirmed + c.exceptions;
        return (
          <Card key={c.id} title={c.title} aside={`${answered} of ${c.asked} answered`}>
            <p className="small">{c.statement}</p>
            <p className="muted small">{[c.period, c.due_on && `due ${day(c.due_on)}`, c.control && `backs control: ${c.control}`].filter(Boolean).join(' · ')}</p>
            <Meter pct={c.asked ? Math.round((answered / c.asked) * 100) : 0} tone={c.exceptions ? 'bad' : c.late ? 'warn' : 'good'} />
            <ul className={g.list}>
              {c.responses.map((r) => (
                <li key={r.user_id}>
                  <div className={g.grow}><strong>{r.name}</strong>{r.comment && <span className="small">{r.comment}</span>}{r.answered_at && <span className="muted small">{when(r.answered_at)}</span>}</div>
                  <Pill tone={ANSWER[r.answer].tone}>{ANSWER[r.answer].label}</Pill>
                </li>
              ))}
            </ul>
            {answered === 0 && <div className="form-actions"><button className="small danger" disabled={busy} onClick={() => remove(c)}>Delete</button></div>}
          </Card>
        );
      }))}
      {!data.can_manage && <p className="muted small">Want to ask others? An owner, admin or accountant can. See also <Link href="/dashboard/governance/policies">Policies</Link>.</p>}

      {adding && <AskForm data={data} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); reload(); }} />}
      {answering && <AnswerForm item={answering} onClose={() => setAnswering(null)} onSaved={() => { setAnswering(null); reload(); }} />}
    </GovPage>
  );
}

function AnswerForm({ item, onClose, onSaved }: { item: Mine; onClose: () => void; onSaved: () => void }) {
  const [answer, setAnswer] = useState<'confirmed' | 'exception'>('confirmed');
  const [comment, setComment] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('grc', 'at8351_respond', { p_attestation: item.id, p_answer: answer, p_comment: comment });
        toast.success('Answer saved', { detail: 'It can’t be changed now, so it stands as your record.' });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={item.title} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p>{item.statement}</p>
        <label className="row"><input type="radio" name="answer" checked={answer === 'confirmed'} onChange={() => setAnswer('confirmed')} /> I confirm this is true</label>
        <label className="row"><input type="radio" name="answer" checked={answer === 'exception'} onChange={() => setAnswer('exception')} /> Not fully, there is an exception</label>
        <label>{answer === 'exception' ? 'What is the exception?' : 'Note (optional)'}<textarea required={answer === 'exception'} minLength={answer === 'exception' ? 5 : undefined} maxLength={2000} value={comment} onChange={(e) => setComment(e.target.value)} /></label>
        <p className="muted small">Your answer is final once saved.</p>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Save answer</button></div>
      </form>
    </Modal>
  );
}

function AskForm({ data, onClose, onSaved }: { data: Data; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: '', statement: '', period: '', due_on: '', control_id: '' });
  const [people, setPeople] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const toggle = (id: string) => setPeople((now) => (now.includes(id) ? now.filter((p) => p !== id) : [...now, id]));
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!people.length) { setError('Pick at least one person to ask'); return; }
    run(async () => {
      try {
        await rpc('grc', 'at8351_save', { p_data: form, p_people: people });
        toast.success('Sent', { detail: `${people.length} ${people.length === 1 ? 'person' : 'people'} will see it on this screen.` });
        onSaved();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title="Ask for an attestation" onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Title<input required maxLength={200} value={form.title} onChange={(e) => set('title', e.target.value)} placeholder="e.g. Q4 sales controls sign-off" /></label>
        <label>Statement they confirm<textarea required maxLength={4000} value={form.statement} onChange={(e) => set('statement', e.target.value)} placeholder="e.g. The controls I own worked all quarter, and I know of no fraud or errors." /></label>
        <div className="form-grid">
          <label>Period<input maxLength={60} value={form.period} onChange={(e) => set('period', e.target.value)} placeholder="e.g. Q4 2026" /></label>
          <label>Answer by<input type="date" value={form.due_on} onChange={(e) => set('due_on', e.target.value)} /></label>
          <label>Backs control<select value={form.control_id} onChange={(e) => set('control_id', e.target.value)}><option value="">None</option>{data.controls.map((c) => <option key={c.id} value={c.id}>{c.title}</option>)}</select></label>
        </div>
        <fieldset><legend>Who to ask</legend>
          {data.people.map((p) => <label key={p.id} className="row"><input type="checkbox" checked={people.includes(p.id)} onChange={() => toggle(p.id)} /> {p.name}{p.is_me ? ' (you)' : ''}</label>)}
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Send</button></div>
      </form>
    </Modal>
  );
}
