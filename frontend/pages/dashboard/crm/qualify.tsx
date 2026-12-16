import Link from 'next/link';
import { useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Pill, hasText } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// Lead qualification (8241): four questions per open lead (budget, decision maker, need, timing) and a rule-based verdict
// with its reason. Converting and disqualifying stay on the lead's own screen.

export default function QualifyPage() {
  return <AppShell><Qualify /></AppShell>;
}

type Answer = 'yes' | 'no' | 'unknown';
type Key = 'budget' | 'authority' | 'need' | 'timing';
type Verdict = 'qualified' | 'not_a_fit' | 'keep_working' | 'not_checked';
type Lead = {
  id: string; name: string; company_name: string | null; source: string | null; status: string; score: number; owner_email: string | null;
  budget: Answer; authority: Answer; need: Answer; timing: Answer; notes: Partial<Record<Key, string>>; checked_at: string | null;
  verdict: Verdict; why: string;
};
type Data = { can_write: boolean; leads: Lead[] };

const QUESTIONS: { key: Key; label: string; help: string }[] = [
  { key: 'need', label: 'Real need', help: 'They have a problem we solve' },
  { key: 'budget', label: 'Budget', help: 'They have money set aside for this' },
  { key: 'authority', label: 'Decision maker', help: 'We are talking to the person who decides, or they are involved' },
  { key: 'timing', label: 'Timing', help: 'They want to buy within the next 3 months' }
];
const VERDICT: Record<Verdict, { label: string; tone: 'good' | 'warn' | 'bad' | 'muted' }> = {
  qualified: { label: 'Qualified', tone: 'good' }, keep_working: { label: 'Keep working', tone: 'warn' },
  not_a_fit: { label: 'Not a fit', tone: 'bad' }, not_checked: { label: 'Not checked', tone: 'muted' }
};
const ANSWER: Record<Answer, string> = { yes: 'Yes', no: 'No', unknown: 'Not sure' };
type Filter = 'all' | Verdict;

function Qualify() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [q, setQ] = useState('');
  const [filter, setFilter] = useState<Filter>('all');
  const [open, setOpen] = useState<Lead | null>(null);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('crm', 'lead_qualification_list'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const leads = data?.leads || [];
  const count = (v: Verdict) => leads.filter((l) => l.verdict === v).length;
  const shown = leads.filter((l) => (filter === 'all' || l.verdict === filter) && hasText(q, l.name, l.company_name, l.source, l.owner_email));

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <div>
          <h1>Qualify leads</h1>
          <p className="muted">Answer four quick questions for each open lead. We tell you which ones are ready to become deals and which to let go.</p>
        </div>
      </div>
      <ErrorNotice title="Leads didn’t load" message={error} onRetry={load} />
      {!data && !error && <div className="stack" role="status" aria-label="Loading leads"><SkeletonStats count={4} /><SkeletonTable rows={6} columns={5} /></div>}
      {data && leads.length === 0 && (
        <EmptyState icon="inbox" title="No open leads" line="New and in-progress leads show here so you can check them." action={{ label: 'Go to leads', href: '/dashboard/crm/leads' }} />
      )}
      {data && leads.length > 0 && (
        <>
          <div className="stats">
            <Stat label="Qualified" value={count('qualified')} tone="good" note="Ready to become deals" />
            <Stat label="Keep working" value={count('keep_working')} tone={count('keep_working') ? 'warn' : undefined} />
            <Stat label="Not a fit" value={count('not_a_fit')} tone={count('not_a_fit') ? 'bad' : undefined} note="Think about disqualifying" />
            <Stat label="Not checked" value={count('not_checked')} />
          </div>
          <ListFilter<Filter> q={q} onQ={setQ} placeholder="Search leads, companies or sources" value={filter} onChange={setFilter} shown={shown.length} noun="leads"
            options={[
              { value: 'all', label: `All ${leads.length}` }, { value: 'qualified', label: `Qualified ${count('qualified')}` },
              { value: 'keep_working', label: `Keep working ${count('keep_working')}` }, { value: 'not_a_fit', label: `Not a fit ${count('not_a_fit')}` },
              { value: 'not_checked', label: `Not checked ${count('not_checked')}` }
            ]} />
          <div className="card table-wrap">
            <table>
              <thead><tr><th>Lead</th><th className="num">Score</th>{QUESTIONS.map((x) => <th key={x.key}>{x.label}</th>)}<th>Verdict</th><th /></tr></thead>
              <tbody>
                {shown.length === 0 && <tr><td colSpan={8}><EmptyState compact icon="search" title="No leads match" line="Try a different search or filter." /></td></tr>}
                {shown.map((l) => (
                  <tr key={l.id}>
                    <td className="wrap"><Link href={`/dashboard/crm/lead/${l.id}`}><strong>{l.name}</strong></Link>
                      <div className="muted small">{[l.company_name, l.source, l.owner_email].filter(Boolean).join(' · ')}</div></td>
                    <td className="num">{l.score}</td>
                    {QUESTIONS.map((x) => <td key={x.key}><AnswerPill a={l[x.key]} /></td>)}
                    <td className="wrap"><Pill tone={VERDICT[l.verdict].tone}>{VERDICT[l.verdict].label}</Pill><div className="muted small">{l.why}</div></td>
                    <td>{data.can_write && <button onClick={() => setOpen(l)}>{l.checked_at ? 'Update' : 'Check'}</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}
      {open && <CheckForm lead={open} onClose={() => setOpen(null)} onSaved={async () => { setOpen(null); await load(); }} />}
    </div>
  );
}

function AnswerPill({ a }: { a: Answer }) {
  return <Pill tone={a === 'yes' ? 'good' : a === 'no' ? 'bad' : 'muted'}>{ANSWER[a]}</Pill>;
}

function CheckForm({ lead, onClose, onSaved }: { lead: Lead; onClose: () => void; onSaved: () => Promise<void> }) {
  const [answers, setAnswers] = useState<Record<Key, Answer>>({ budget: lead.budget, authority: lead.authority, need: lead.need, timing: lead.timing });
  const [notes, setNotes] = useState<Partial<Record<Key, string>>>(lead.notes || {});
  const { busy, run } = useSubmit();

  const save = () => run(async () => {
    try {
      const v = await rpc<{ verdict: Verdict; why: string }>('crm', 'lead_qualification_save', {
        p_lead: lead.id, p_budget: answers.budget, p_authority: answers.authority, p_need: answers.need, p_timing: answers.timing, p_notes: notes
      });
      toast.success(`Saved: ${VERDICT[v.verdict]?.label || 'checked'}`, { detail: v.why });
      await onSaved();
    } catch (err: any) {
      toast.error(err?.message || 'That did not save');
    }
  });

  return (
    <Modal title={`Qualify ${lead.name}`} onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
        {QUESTIONS.map((x) => (
          <fieldset key={x.key} className="stack">
            <legend><strong>{x.label}</strong> <span className="muted small">{x.help}</span></legend>
            <div role="radiogroup" aria-label={x.label} style={{ display: 'flex', gap: 12 }}>
              {(['yes', 'no', 'unknown'] as Answer[]).map((a) => (
                <label key={a}><input type="radio" name={x.key} checked={answers[x.key] === a} onChange={() => setAnswers({ ...answers, [x.key]: a })} /> {ANSWER[a]}</label>
              ))}
            </div>
            <input type="text" maxLength={500} placeholder="Note (optional)" aria-label={`${x.label} note`}
              value={notes[x.key] || ''} onChange={(e) => setNotes({ ...notes, [x.key]: e.target.value })} />
          </fieldset>
        ))}
        <div style={{ display: 'flex', gap: 8 }}>
          <button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
          <button type="button" onClick={onClose} disabled={busy}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
