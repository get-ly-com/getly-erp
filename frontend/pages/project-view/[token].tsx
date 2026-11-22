import Head from 'next/head';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import { getSupabase } from '@/lib/supabase';
import s from '@/styles/customer-onboarding.module.css';

// Public, read-only: a client opens the project link the team shared (public.project_shared, migration 920).
// Shows progress plus only what the team chose: picked or all tasks, milestones, issued minutes and completed
// inspections marked for the client. No names of team members on tasks.
const RESULT: Record<string, string> = { pass: 'Passed', fail: 'Failed', pass_with_actions: 'Passed with actions' };
const STATUS: Record<string, string> = { planned: 'Planned', active: 'In progress', on_hold: 'On hold', done: 'Complete', cancelled: 'Cancelled' };

const day = (v?: string | null) => (v ? new Date(`${String(v).slice(0, 10)}T00:00:00`).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' }) : '');

function answerText(item: any) {
  const a = item.answer;
  if (a === undefined || a === null || a === '') return 'Not answered';
  if (item.kind === 'check') return a === 'pass' ? 'Pass' : a === 'fail' ? 'Fail' : 'N/A';
  if (item.kind === 'yes_no') return a === 'yes' ? 'Yes' : a === 'no' ? 'No' : 'N/A';
  return String(a);
}

export default function SharedProject() {
  const router = useRouter();
  const token = typeof router.query.token === 'string' ? router.query.token : '';
  const [p, setP] = useState<any>(null);
  const [state, setState] = useState<'loading' | 'ok' | 'missing'>('loading');

  useEffect(() => {
    if (!token) return;
    getSupabase().schema('public').rpc('project_shared', { p_token: token })
      .then(({ data, error }) => { if (error || !data) setState('missing'); else { setP(data); setState('ok'); } });
  }, [token]);

  const progress = Number(p?.progress || 0);
  const open = (p?.tasks || []).filter((t: any) => !t.done);
  const done = (p?.tasks || []).filter((t: any) => t.done);

  return (
    <div className={s.publicShell}>
      <Head><title>{p ? `${p.name} progress` : 'Project progress'}</title><meta name="robots" content="noindex" /></Head>
      <main className={s.publicBody}>
        {state === 'loading' && <p style={{ textAlign: 'center' }}>Loading…</p>}
        {state === 'missing' && <div className="card"><p style={{ margin: 0, textAlign: 'center' }}>This link has expired or was turned off. Ask your project contact for a new one.</p></div>}
        {state === 'ok' && p && <>
          <p className="muted" style={{ margin: 0 }}>{p.company}{p.customer ? ` for ${p.customer}` : ''}</p>
          <div className="card stack">
            <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12, flexWrap: 'wrap', alignItems: 'baseline' }}>
              <h1 style={{ margin: 0 }}>{p.name}</h1>
              <span className="badge">{STATUS[p.status] || p.status}</span>
            </div>
            {p.description && <p className="muted" style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{p.description}</p>}
            {p.message && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{p.message}</p>}
            <div>
              <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8 }} className="small">
                <b>{progress}% done</b><span className="muted">{p.tasks_done} of {p.tasks_total} tasks</span>
              </div>
              <div style={{ height: 8, borderRadius: 999, background: 'var(--sunken, #e9ebef)', overflow: 'hidden', marginTop: 6 }} role="progressbar"
                aria-valuenow={progress} aria-valuemin={0} aria-valuemax={100}>
                <span style={{ display: 'block', height: '100%', width: `${Math.min(100, progress)}%`, background: 'var(--good, #1f9d55)' }} />
              </div>
            </div>
            <dl className="small" style={{ display: 'grid', gridTemplateColumns: 'max-content 1fr', gap: '4px 12px', margin: 0 }}>
              {p.start_date && <><dt className="muted">Start</dt><dd>{day(p.start_date)}</dd></>}
              {p.end_date && <><dt className="muted">Planned finish</dt><dd>{day(p.end_date)}</dd></>}
              {p.updated_at && <><dt className="muted">Last update</dt><dd>{day(p.updated_at)}</dd></>}
            </dl>
          </div>

          {(p.milestones || []).length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Milestones</h2>
              <ul style={{ listStyle: 'none', margin: 0, padding: 0 }}>
                {p.milestones.map((m: any, i: number) => (
                  <li key={i} style={{ display: 'flex', justifyContent: 'space-between', gap: 8, padding: '6px 0', borderBottom: '1px solid var(--border, #e5e7eb)' }}>
                    <span>{m.reached ? '✓ ' : ''}{m.name}</span>
                    <span className="muted small">{m.reached ? `Reached ${day(m.reached_at)}` : m.due_date ? `Due ${day(m.due_date)}` : ''}</span>
                  </li>
                ))}
              </ul>
            </div>
          )}

          {(p.tasks || []).length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Work</h2>
              {open.length > 0 && <>
                <h3 style={{ margin: 0 }} className="small">Still to do ({open.length})</h3>
                <ul style={{ margin: 0, paddingLeft: 18 }} className="small">
                  {open.map((t: any, i: number) => <li key={i}>{t.title} <span className="muted">{[t.stage, t.due_date && `due ${day(t.due_date)}`].filter(Boolean).join(', ')}</span></li>)}
                </ul>
              </>}
              {done.length > 0 && <>
                <h3 style={{ margin: 0 }} className="small">Done ({done.length})</h3>
                <ul style={{ margin: 0, paddingLeft: 18 }} className="small">
                  {done.map((t: any, i: number) => <li key={i}>{t.title} {t.done_on && <span className="muted">{day(t.done_on)}</span>}</li>)}
                </ul>
              </>}
            </div>
          )}

          {(p.meetings || []).length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Meeting minutes</h2>
              {p.meetings.map((m: any) => (
                <details key={m.code} style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 8 }}>
                  <summary><b>{m.code} {m.title}</b> <span className="muted small">{day(m.held_on)}{m.location ? `, ${m.location}` : ''}</span></summary>
                  <div className="stack small" style={{ marginTop: 8 }}>
                    {(m.attendees || []).length > 0 && <p style={{ margin: 0 }}><b>Attendees:</b> {m.attendees.map((a: any) => `${a.name}${a.company ? ` (${a.company})` : ''}${a.present ? '' : ', apologies'}`).join('; ')}</p>}
                    {(m.agenda || []).length > 0 && (
                      <ol style={{ margin: 0, paddingLeft: 18 }}>
                        {m.agenda.map((g: any, i: number) => <li key={i}><b>{g.title}</b>{g.notes && <div style={{ whiteSpace: 'pre-wrap' }}>{g.notes}</div>}</li>)}
                      </ol>
                    )}
                    {m.notes && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{m.notes}</p>}
                    {(m.actions || []).length > 0 && <>
                      <b>Actions</b>
                      <ul style={{ margin: 0, paddingLeft: 18 }}>
                        {m.actions.map((a: any, i: number) => <li key={i} style={{ textDecoration: a.done ? 'line-through' : 'none' }}>{a.text} <span className="muted">{[a.owner, a.due_date && `due ${day(a.due_date)}`].filter(Boolean).join(', ')}</span></li>)}
                      </ul>
                    </>}
                    {m.next_meeting_on && <p className="muted" style={{ margin: 0 }}>Next meeting {day(m.next_meeting_on)}</p>}
                  </div>
                </details>
              ))}
            </div>
          )}

          {(p.inspections || []).length > 0 && (
            <div className="card stack">
              <h2 style={{ margin: 0 }}>Inspections</h2>
              {p.inspections.map((x: any) => (
                <details key={x.code} style={{ borderTop: '1px solid var(--border, #e5e7eb)', paddingTop: 8 }}>
                  <summary><b>{x.code} {x.title}</b> <span className={`badge ${x.result === 'pass' ? 'good' : x.result === 'fail' ? 'bad' : 'warn'}`}>{RESULT[x.result] || x.result}</span>{' '}
                    <span className="muted small">{day(x.completed_on)}{x.location ? `, ${x.location}` : ''}</span></summary>
                  <div className="stack small" style={{ marginTop: 8 }}>
                    {x.summary && <p style={{ margin: 0, whiteSpace: 'pre-wrap' }}>{x.summary}</p>}
                    <ul style={{ margin: 0, paddingLeft: 18 }}>
                      {(x.items || []).map((it: any, i: number) => <li key={i}>{it.section ? `${it.section}: ` : ''}{it.text} <b>{answerText(it)}</b>{it.note && <span className="muted"> ({it.note})</span>}</li>)}
                    </ul>
                    {x.signed_name && <p className="muted" style={{ margin: 0 }}>Signed off by {x.signed_name}</p>}
                  </div>
                </details>
              ))}
            </div>
          )}
          {p.expires_at && <p className="muted small" style={{ textAlign: 'center', margin: 0 }}>This link stops working after {day(new Date(new Date(p.expires_at).getTime() - 86400000).toISOString())}.</p>}
        </>}
      </main>
    </div>
  );
}
