import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import CrmNav from '@/components/CrmNav';
import Drawer from '@/components/Drawer';
import { Facts, rowOpener } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate } from '@/lib/api';
import { post } from '@/lib/connectClient';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/crm.module.css';
import ErrorNotice from '@/components/ErrorNotice';
import { confirmDialog } from '@/components/ConfirmDialog';

type Step = {
  kind: 'email' | 'task' | 'wait' | 'sms' | 'whatsapp'; task_kind?: string; template_id?: string; subject?: string; body?: string; wait_days?: number | string;
  wa_template_id?: string | null; wa_params?: string[] | null;
};
type WaTemplate = { id: string; name: string; language: string; body: string; variables: number };
type CustomerEvent = { key: string; module: string; label: string; audience: string; hint: string; sort: number };

const STATUS_NAMES: Record<string, string> = {
  active: 'Active', paused: 'Paused', finished: 'Finished', replied: 'Replied', unsubscribed: 'Unsubscribed', won: 'Deal won'
};
const STATUS_BADGE: Record<string, string> = { active: 'open', finished: 'won', won: 'won', replied: 'won', unsubscribed: 'lost', paused: '' };
const TASK_NAMES: Record<string, string> = { call: 'Call', linkedin: 'LinkedIn', other: 'Task' };

const stepLine = (step: Step, templates: any[], waTemplates: WaTemplate[] = []) => {
  if (step.kind === 'wait') return `Wait ${step.wait_days} ${Number(step.wait_days) === 1 ? 'day' : 'days'}`;
  if (step.kind === 'email') return `Email: ${templates.find((t) => t.id === step.template_id)?.name || step.subject || 'template'}`;
  if (step.kind === 'sms') return `Text: ${(step.body || '').length > 40 ? `${(step.body || '').slice(0, 40)}…` : step.body || 'message'}`;
  if (step.kind === 'whatsapp') return `WhatsApp: ${waTemplates.find((t) => t.id === step.wa_template_id)?.name || 'template'}`;
  return `${TASK_NAMES[step.task_kind || 'other']}: ${step.subject}`;
};

export default function Sequences() {
  return <AppShell><SequencesApp /></AppShell>;
}

function SequencesApp() {
  const [sequences, setSequences] = useState<any[] | null>(null);
  const [enrollments, setEnrollments] = useState<any[]>([]);
  const [outbox, setOutbox] = useState<any[]>([]);
  const [templates, setTemplates] = useState<any[]>([]);
  const [emailStatus, setEmailStatus] = useState<any>(null);
  const [waTemplates, setWaTemplates] = useState<WaTemplate[]>([]);
  const [triggers, setTriggers] = useState<CustomerEvent[]>([]);
  const [filter, setFilter] = useState('');
  const [editing, setEditing] = useState<any>(null);
  const [enrolling, setEnrolling] = useState<any>(null);
  const [openId, setOpenId] = useState<string | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      const [list, rows, ready] = await Promise.all([
        rpc('crm', 'list_sequences'),
        rpc('crm', 'list_sequence_enrollments', { p_sequence: filter || null }),
        rpc('crm', 'sequence_outbox')
      ]);
      setSequences(list);
      setEnrollments(rows);
      setOutbox(ready);
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };

  // Due steps also run every 15 minutes on the server; opening the page runs them right away too
  useEffect(() => {
    rpc('crm', 'process_sequences').catch(() => null).finally(load);
    api.get('/api/crm/email-templates').then(setTemplates).catch(() => setTemplates([]));
    api.get('/api/crm/emails/status').then(setEmailStatus).catch(() => setEmailStatus(null));
    // WhatsApp templates and the customer events a sequence can start on come from the messaging hub
    rpc('core', 'msg_overview').then((o: any) => {
      setWaTemplates(o?.wa_templates || []);
      setTriggers((o?.events || []).filter((e: CustomerEvent) => e.audience === 'customer' && e.key !== 'custom.manual' && e.key !== 'crm.sequence')
        .sort((a: CustomerEvent, b: CustomerEvent) => a.sort - b.sort));
    }).catch(() => null);
    // Look for replies in a connected mailbox (needs read access); a reply stops that person's sequences
    post<any>('/api/crm/email-replies').then((r) => { if (r?.replies) load(); }).catch(() => null);
  }, []);
  useEffect(() => { if (sequences) load(); }, [filter]);

  const act = (row: any, action: string) => run(async () => {
    if (action === 'remove' && !(await confirmDialog(`Take ${row.contact_name} out of ${row.sequence_name}?`))) return;
    try {
      await rpc('crm', 'set_sequence_enrollment', { p_enrollment: row.id, p_action: action });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });

  // Sends through the same CRM email sender the Send email form uses
  const send = (item: any) => run(async () => {
    try {
      const sent = await api.post('/api/crm/emails', { contact_id: item.contact_id, to: item.contact_email, subject: item.subject, body: item.body });
      await rpc('crm', 'sequence_email_sent', { p_event: item.event_id, p_email: sent?.id || null });
      toast.success('Email sent', { detail: item.contact_email });
      await load();
    } catch (err: any) {
      toast.error(err.message);
    }
  });
  const skip = (item: any) => run(async () => {
    await rpc('crm', 'sequence_email_sent', { p_event: item.event_id, p_email: null }).catch((err) => toast.error(err.message));
    await load();
  });

  const canSend = emailStatus?.configured && Number(emailStatus.left_today) > 0;
  const triggerName = (key: string) => triggers.find((e) => e.key === key)?.label || key;

  return (
    <div className="stack">
      <CrmNav />
      <div className="page-head">
        <h1>Sequences</h1>
        <div className="row-actions">
          <button className="primary" onClick={() => setEditing({ name: '', description: '', active: true, steps: [{ kind: 'email' }] })}>New sequence</button>
        </div>
      </div>
      <p className="muted">
        A sequence is a set of follow-up steps: emails, texts, WhatsApp messages, calls, LinkedIn touches and waits. Tasks land in Activities.
        Texts and WhatsApp messages go out by themselves through your messaging settings. A sequence can also start on its own when something happens, such as a first purchase.
        Emails are prepared from your templates and wait below for you to send. People leave a sequence when they reply, unsubscribe or a deal of theirs is won.
        Replies are picked up from the shared inbox, and from Gmail or Outlook once the connector can read mail. Otherwise use Replied when they write back.
        Opens are a hint only: Apple Mail and some company filters open every email on their own.
      </p>

      <ErrorNotice message={error} onRetry={load} />
      {!sequences && !error && <SkeletonTable rows={4} columns={5} />}

      {sequences && (
        <>
          {sequences.length > 0 && (
            <div className="stats">
              <Stat label="Emails ready to send" value={outbox.length} tone={outbox.length ? 'warn' : 'good'} note={outbox.length ? 'Waiting for you below' : 'Nothing waiting'} />
              <Stat label="People active" value={sequences.reduce((sum, seq) => sum + Number(seq.active_count || 0), 0)} note={`in ${sequences.filter((seq) => seq.active).length} running ${sequences.filter((seq) => seq.active).length === 1 ? 'sequence' : 'sequences'}`} />
              <Stat label="Finished" value={sequences.reduce((sum, seq) => sum + Number(seq.finished || 0), 0)} />
              {(() => {
                const total = (key: string) => sequences.reduce((sum, seq) => sum + Number(seq[key] || 0), 0);
                const sent = total('emails_sent');
                const pct = (n: number) => (sent ? `${Math.round((n / sent) * 100)}% of ${sent} sent` : 'No emails sent yet');
                return (
                  <>
                    <Stat label="Replied" value={total('emails_replied')} tone={total('emails_replied') ? 'good' : undefined} note={pct(total('emails_replied'))} />
                    <Stat label="Clicked" value={total('emails_clicked')} note={pct(total('emails_clicked'))} />
                    <Stat label="Opened" value={total('emails_opened')} note={sent ? `${pct(total('emails_opened'))}, a hint only` : 'No emails sent yet'} />
                  </>
                );
              })()}
            </div>
          )}
          {outbox.length > 0 && (
            <div className={styles.attention} role="note">
              <span className="grow"><strong>{outbox.length} {outbox.length === 1 ? 'email is' : 'emails are'} ready.</strong> Send or skip them so each sequence keeps moving.</span>
              <a className="button" href="#outbox-title">Go to emails</a>
            </div>
          )}
          <div className="card table-wrap" aria-live="polite">
            <table>
              <thead><tr><th>Sequence</th><th className={styles.hideSm}>Steps</th><th className={`num ${styles.hideSm}`}>Enrolled</th><th className="num">Active</th><th className={`num ${styles.hideSm}`}>Finished</th><th className={`num ${styles.hideSm}`}>Stopped</th><th className={`num ${styles.hideSm}`}>Emails</th><th className={`num ${styles.hideSm}`}>Texts</th><th className={`num ${styles.hideSm}`} title="Opened / clicked / replied">Opened · clicked · replied</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {sequences.length === 0 && (
                  <tr><td colSpan={10}><EmptyState compact icon="sparkle" title="No sequences yet" line="Line up a few emails and calls once, then add people and let it run."
                    action={{ label: 'New sequence', onClick: () => setEditing({ name: '', description: '', active: true, steps: [{ kind: 'email' }] }) }} /></td></tr>
                )}
                {sequences.map((seq) => (
                  <tr key={seq.id} {...rowOpener(() => setOpenId(seq.id))} aria-label={`Open sequence ${seq.name}`}>
                    <td className="wrap">{seq.name}{!seq.active && <span className="badge"> off</span>}{seq.description && <div className="muted">{seq.description}</div>}
                      {seq.trigger_event && <div className="muted small">Starts when: {triggerName(seq.trigger_event)}</div>}</td>
                    <td className={`wrap muted ${styles.hideSm}`}>{seq.steps.map((s: Step) => stepLine(s, templates, waTemplates)).join(' → ')}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.enrolled}</td>
                    <td className="num">{seq.active_count}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.finished}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.stopped}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.emails_sent || 0}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.texts_sent || 0}</td>
                    <td className={`num ${styles.hideSm}`}>{seq.emails_opened || 0} · {seq.emails_clicked || 0} · {seq.emails_replied || 0}</td>
                    <td>
                      <div className="row-actions">
                        <button disabled={!seq.active} aria-label={`Add people to ${seq.name}`} onClick={() => setEnrolling(seq)}>Add people</button>
                        <button aria-label={`Edit ${seq.name}`} onClick={() => setEditing(seq)}>Edit</button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>

          {outbox.length > 0 && (
            <div className="card table-wrap">
              <h2 id="outbox-title">Emails ready to send</h2>
              {!canSend && <p className="muted">{emailStatus?.configured ? 'You have reached today’s email limit. These will wait until tomorrow.' : 'Email sending isn’t set up yet, so these wait here. You can also find them in Activities.'}</p>}
              <table>
                <thead><tr><th>To</th><th>Subject</th><th>Sequence</th><th /></tr></thead>
                <tbody>
                  {outbox.map((item) => (
                    <tr key={item.event_id}>
                      <td className="wrap"><Link href={`/dashboard/crm/contact/${item.contact_id}`}>{item.contact_name}</Link><div className="muted">{item.contact_email}</div></td>
                      <td className="wrap" title={item.body}>{item.subject}</td>
                      <td>{item.sequence_name}</td>
                      <td>
                        <div className="row-actions">
                          <button className="primary" disabled={busy || !canSend} onClick={() => send(item)}>Send</button>
                          <button disabled={busy} onClick={() => skip(item)}>Skip</button>
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}

          <div className="card table-wrap">
            <div className="page-head">
              <h2>People in sequences</h2>
              <select aria-label="Sequence" value={filter} onChange={(e) => setFilter(e.target.value)}>
                <option value="">All sequences</option>
                {sequences.map((seq) => <option key={seq.id} value={seq.id}>{seq.name}</option>)}
              </select>
            </div>
            <table>
              <thead><tr><th>Contact</th><th>Sequence</th><th>Step</th><th>Next</th><th>Status</th><th /></tr></thead>
              <tbody>
                {enrollments.length === 0 && (
                  <tr><td colSpan={6}><EmptyState compact icon="user" title="Nobody is in a sequence yet" line="Use Add people above, or Add to sequence on a contact." /></td></tr>
                )}
                {enrollments.map((row) => (
                  <tr key={row.id}>
                    <td className="wrap"><Link href={`/dashboard/crm/contact/${row.contact_id}`}>{row.contact_name}</Link></td>
                    <td>{row.sequence_name}</td>
                    <td>{Math.min(row.current_step + 1, row.step_count)} of {row.step_count}</td>
                    <td>{row.status === 'active' && row.next_run_at ? formatDate(row.next_run_at) : '—'}</td>
                    <td><span className={`badge ${STATUS_BADGE[row.status] || ''}`}>{STATUS_NAMES[row.status] || row.status}</span>
                      {row.stop_reason && row.status !== 'active' && <div className="muted">{row.stop_reason}</div>}
                      {Number(row.emails_sent) > 0 && (
                        <div className="muted small">{row.emails_sent} sent{row.opened ? ', opened' : ''}{row.clicked ? ', clicked' : ''}{row.replied ? ', replied' : ''}</div>
                      )}</td>
                    <td>
                      <div className="row-actions">
                        {row.status === 'active' && <button disabled={busy} onClick={() => act(row, 'pause')}>Pause</button>}
                        {row.status === 'paused' && <button disabled={busy} onClick={() => act(row, 'resume')}>Resume</button>}
                        {(row.status === 'active' || row.status === 'paused') && <button disabled={busy} onClick={() => act(row, 'replied')}>Replied</button>}
                        <button disabled={busy} className="danger" aria-label={`Remove ${row.contact_name} from ${row.sequence_name}`} onClick={() => act(row, 'remove')}>Remove</button>
                      </div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </>
      )}

      {(() => {
        const seq = sequences?.find((item) => item.id === openId);
        const people = seq ? enrollments.filter((row) => row.sequence_id === seq.id || row.sequence_name === seq.name).slice(0, 8) : [];
        return (
          <Drawer open={!!seq} title={seq?.name || ''} subtitle={seq?.description} onClose={() => setOpenId(null)}
            footer={seq && (
              <div className="row-actions">
                <button disabled={!seq.active} onClick={() => { setOpenId(null); setEnrolling(seq); }}>Add people</button>
                <button className="primary" onClick={() => { setOpenId(null); setEditing(seq); }}>Edit sequence</button>
              </div>
            )}>
            {seq && (
              <div className="stack">
                <Facts items={[
                  ['Status', seq.active ? 'On' : 'Off'],
                  ['Starts', seq.trigger_event ? `By itself when: ${triggerName(seq.trigger_event)}` : 'When you add people'],
                  ['Enrolled', seq.enrolled],
                  ['Active', seq.active_count],
                  ['Finished', seq.finished],
                  ['Stopped', seq.stopped],
                  ['Emails sent', seq.emails_sent || 0],
                  ['Texts sent', seq.texts_sent || 0],
                  ['Opened', `${seq.emails_opened || 0} (a hint only)`],
                  ['Clicked', seq.emails_clicked || 0],
                  ['Replied', `${seq.emails_replied || 0} emails, ${seq.replied_people || 0} people stopped`]
                ]} />
                <h3>Steps</h3>
                <ol>{seq.steps.map((step: Step, i: number) => <li key={i}>{stepLine(step, templates, waTemplates)}</li>)}</ol>
                <EmailVersions sequenceId={seq.id} />
                <h3>People in it</h3>
                {people.length === 0 ? <EmptyState compact icon="user" title="Nobody in this sequence" line="Use Add people to start someone on it." /> : (
                  <ul className="stack" style={{ listStyle: 'none', padding: 0, margin: 0 }}>
                    {people.map((row) => (
                      <li key={row.id}>
                        <Link href={`/dashboard/crm/contact/${row.contact_id}`}>{row.contact_name}</Link>{' '}
                        <span className={`badge ${STATUS_BADGE[row.status] || ''}`}>{STATUS_NAMES[row.status] || row.status}</span>
                      </li>
                    ))}
                  </ul>
                )}
              </div>
            )}
          </Drawer>
        );
      })()}

      {editing && <SequenceForm initial={editing} templates={templates} waTemplates={waTemplates} triggers={triggers} onClose={() => setEditing(null)} onSaved={async () => { toast.success('Sequence saved'); await load(); }} />}
      {enrolling && <EnrollForm sequence={enrolling} onClose={() => setEnrolling(null)} onSaved={load} />}
    </div>
  );
}

function SequenceForm({ initial, templates, waTemplates, triggers, onClose, onSaved }: {
  initial: any; templates: any[]; waTemplates: WaTemplate[]; triggers: CustomerEvent[]; onClose: () => void; onSaved: () => void;
}) {
  const [form, setForm] = useState({ name: initial.name || '', description: initial.description || '', active: initial.active !== false, trigger: initial.trigger_event || '' });
  const [steps, setSteps] = useState<Step[]>(initial.steps?.length ? initial.steps : [{ kind: 'email' }]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const setStep = (index: number, change: Partial<Step>) => setSteps(steps.map((s, i) => (i === index ? { ...s, ...change } : s)));
  const move = (index: number, by: number) => {
    const next = [...steps];
    [next[index], next[index + by]] = [next[index + by], next[index]];
    setSteps(next);
  };
  const changeKind = (index: number, kind: Step['kind']) =>
    setStep(index, kind === 'wait' ? { kind, wait_days: 2 } : kind === 'task' ? { kind, task_kind: 'call' }
      : kind === 'whatsapp' ? { kind, wa_template_id: '', wa_params: [] } : { kind });
  const pickWaTemplate = (index: number, id: string) => {
    const count = waTemplates.find((t) => t.id === id)?.variables || 0;
    setStep(index, { wa_template_id: id, wa_params: Array.from({ length: count }, (_, i) => steps[index].wa_params?.[i] || '') });
  };
  const setWaParam = (index: number, at: number, value: string) =>
    setStep(index, { wa_params: (steps[index].wa_params || []).map((p, i) => (i === at ? value : p)) });

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        await rpc('crm', 'save_sequence', {
          p_sequence: initial.id || null, p_name: form.name, p_description: form.description, p_active: form.active,
          p_steps: steps.map((s) => ({ ...s, wait_days: s.kind === 'wait' ? Number(s.wait_days) : null })),
          p_trigger_event: form.trigger || null
        });
        onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={initial.id ? `Edit ${initial.name}` : 'New sequence'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Description<input maxLength={300} placeholder="Optional" value={form.description} onChange={(e) => setForm({ ...form, description: e.target.value })} /></label>
        </div>
        <label>Start automatically when…
          <select value={form.trigger} onChange={(e) => setForm({ ...form, trigger: e.target.value })}>
            <option value="">None: add people by hand</option>
            {triggers.map((e) => <option key={e.key} value={e.key}>{e.label}</option>)}
            {form.trigger && !triggers.some((e) => e.key === form.trigger) && <option value={form.trigger}>{form.trigger}</option>}
          </select>
        </label>
        {form.trigger && <p className="muted small">The customer is added to this sequence by themselves each time this happens. You can still add people by hand.</p>}
        <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => setForm({ ...form, active: e.target.checked })} />Turned on</label>

        <h2 style={{ marginTop: 16 }}>Steps</h2>
        <p className="muted">Steps run in order. Write {'{{first_name}}'}, {'{{name}}'}, {'{{company}}'} or {'{{deal}}'} in emails, texts and WhatsApp fills to put in the contact&apos;s details.</p>
        {steps.map((step, index) => (
          <div className="rule-action" key={index}>
            <label>Step {index + 1}
              <select value={step.kind} onChange={(e) => changeKind(index, e.target.value as Step['kind'])}>
                <option value="email">Email</option>
                <option value="sms">Text message (SMS)</option>
                <option value="whatsapp">WhatsApp</option>
                <option value="task">Task</option>
                <option value="wait">Wait</option>
              </select>
            </label>
            {step.kind === 'email' && (
              <label>Template
                <select value={step.template_id || ''} onChange={(e) => setStep(index, { template_id: e.target.value })}>
                  <option value="">Write it here instead</option>
                  {templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}
                </select>
              </label>
            )}
            {step.kind === 'email' && !step.template_id && (
              <>
                <label>Subject<input required maxLength={200} value={step.subject || ''} onChange={(e) => setStep(index, { subject: e.target.value })} /></label>
                <label>Message<textarea required rows={3} value={step.body || ''} onChange={(e) => setStep(index, { body: e.target.value })} /></label>
              </>
            )}
            {step.kind === 'sms' && (
              <label>Text message
                <textarea required rows={3} maxLength={1600} value={step.body || ''} onChange={(e) => setStep(index, { body: e.target.value })} />
                <span className="muted small">{(step.body || '').length} of 1,600 characters. Only numbers that agreed to texts get it.</span>
              </label>
            )}
            {step.kind === 'whatsapp' && (waTemplates.length === 0 ? (
              <p className="muted small">No approved WhatsApp templates yet. <Link href="/dashboard/marketing/whatsapp/templates">Add one</Link>, then pick it here.</p>
            ) : (
              <>
                <label>WhatsApp template
                  <select required value={step.wa_template_id || ''} onChange={(e) => pickWaTemplate(index, e.target.value)}>
                    <option value="">Pick a template</option>
                    {waTemplates.map((t) => <option key={t.id} value={t.id}>{t.name} ({t.language})</option>)}
                  </select>
                </label>
                {(() => {
                  const tpl = waTemplates.find((t) => t.id === step.wa_template_id);
                  if (!tpl) return null;
                  return (
                    <>
                      <p className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{tpl.body}</p>
                      {Array.from({ length: tpl.variables }, (_, at) => (
                        <label key={at}>{`Fills {{${at + 1}}}`}
                          <input required maxLength={500} value={step.wa_params?.[at] || ''} onChange={(e) => setWaParam(index, at, e.target.value)} placeholder="For example {{first_name}}" />
                        </label>
                      ))}
                    </>
                  );
                })()}
              </>
            ))}
            {step.kind === 'task' && (
              <>
                <label>Type
                  <select value={step.task_kind || 'call'} onChange={(e) => setStep(index, { task_kind: e.target.value })}>
                    <option value="call">Call</option>
                    <option value="linkedin">LinkedIn</option>
                    <option value="other">Other task</option>
                  </select>
                </label>
                <label>Task<input required maxLength={190} value={step.subject || ''} onChange={(e) => setStep(index, { subject: e.target.value })} /></label>
              </>
            )}
            {step.kind === 'wait' && (
              <label>Days<input required type="number" min="1" max="365" value={step.wait_days ?? ''} onChange={(e) => setStep(index, { wait_days: e.target.value })} /></label>
            )}
            <div className="row-actions">
              <button type="button" aria-label={`Move step ${index + 1} up`} disabled={index === 0} onClick={() => move(index, -1)}>↑</button>
              <button type="button" aria-label={`Move step ${index + 1} down`} disabled={index === steps.length - 1} onClick={() => move(index, 1)}>↓</button>
              <button type="button" aria-label={`Remove step ${index + 1}`} disabled={steps.length === 1} onClick={() => setSteps(steps.filter((_, i) => i !== index))}>×</button>
            </div>
          </div>
        ))}
        {steps.length < 30 && (
          <div className="row-actions">
            <button type="button" onClick={() => setSteps([...steps, { kind: 'wait', wait_days: 2 }])}>Add wait</button>
            <button type="button" onClick={() => setSteps([...steps, { kind: 'email' }])}>Add email</button>
            <button type="button" onClick={() => setSteps([...steps, { kind: 'sms', body: '' }])}>Add text</button>
            <button type="button" onClick={() => setSteps([...steps, { kind: 'whatsapp', wa_template_id: '', wa_params: [] }])}>Add WhatsApp</button>
            <button type="button" onClick={() => setSteps([...steps, { kind: 'task', task_kind: 'call' }])}>Add task</button>
          </div>
        )}
        {initial.id && <p className="muted">Changing steps affects people already in it from their current step on.</p>}

        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Save sequence</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function EnrollForm({ sequence, onClose, onSaved }: { sequence: any; onClose: () => void; onSaved: () => void }) {
  const [contacts, setContacts] = useState<any[]>([]);
  const [query, setQuery] = useState('');
  const [picked, setPicked] = useState<string[]>([]);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  useEffect(() => {
    api.get('/api/crm/contacts').then((rows) => setContacts(Array.isArray(rows) ? rows : rows?.rows || [])).catch((err) => setError(err.message));
  }, []);

  const shown = contacts.filter((c) => !query.trim() || `${c.name} ${c.email || ''}`.toLowerCase().includes(query.trim().toLowerCase())).slice(0, 100);
  const toggle = (id: string) => setPicked(picked.includes(id) ? picked.filter((p) => p !== id) : [...picked, id]);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const result = await rpc('crm', 'enroll_in_sequence', { p_sequence: sequence.id, p_contacts: picked });
        toast.success(`${result.added} added to ${sequence.name}`,
          result.skipped.length ? { detail: result.skipped.map((s: any) => `${s.name || 'Someone'}: ${s.reason}`).join(', ') } : undefined);
        onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={`Add people to ${sequence.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <input aria-label="Find contacts" placeholder="Find contacts" value={query} onChange={(e) => setQuery(e.target.value)} />
        <div className="stack" style={{ maxHeight: 320, overflowY: 'auto', marginTop: 8 }}>
          {shown.map((c) => (
            <label key={c.id} className="check">
              <input type="checkbox" checked={picked.includes(c.id)} onChange={() => toggle(c.id)} />
              {c.name}{c.email && <span className="muted"> · {c.email}</span>}
            </label>
          ))}
          {shown.length === 0 && <p className="muted">No contacts match.</p>}
        </div>
        <p className="muted">People who unsubscribed, or are already in this sequence, are skipped.</p>
        <ErrorNotice message={error} />
        <div className="form-actions">
          <button className="primary" disabled={busy || picked.length === 0}>Add {picked.length || ''}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

type Version = { id: string | null; label: string; active: boolean; sent: number; replied: number; clicked: number; subject?: string | null; body?: string | null };
type LearningStep = { position: number; subject: string | null; versions: Version[] };

const rate = (v: Version) => (v.sent ? `${Math.round((v.replied / v.sent) * 100)}%` : '—');

// Each email step can have up to 6 versions. New emails go more often to the
// version with the best real reply rate (clicks count a little), so the
// sequence keeps improving as emails are sent.
function EmailVersions({ sequenceId }: { sequenceId: string }) {
  const [steps, setSteps] = useState<LearningStep[] | null>(null);
  const [adding, setAdding] = useState<number | null>(null);
  const [subject, setSubject] = useState('');
  const [body, setBody] = useState('');
  const { busy, run } = useSubmit();

  const load = () => rpc('crm', 'sequence_learning', { p_sequence: sequenceId })
    .then((rows: any) => setSteps(rows || []))
    .catch((err) => { setSteps([]); toast.error(err.message); });
  useEffect(() => { load(); }, [sequenceId]); // eslint-disable-line react-hooks/exhaustive-deps

  const add = (position: number) => run(async () => {
    await rpc('crm', 'add_step_variant', { p_sequence: sequenceId, p_position: position, p_subject: subject, p_body: body });
    toast.success('Version added. New emails will start testing it.');
    setAdding(null); setSubject(''); setBody('');
    await load();
  });
  const toggle = (v: Version) => run(async () => {
    await rpc('crm', 'set_step_variant_active', { p_variant: v.id, p_active: !v.active });
    await load();
  });

  if (!steps || steps.length === 0) return null;
  return (
    <div className="stack">
      <h3>Email versions</h3>
      <p className="muted">Give an email more than one version. Each new email goes more often to the version getting the most replies, so the sequence keeps getting better. Opens are ignored because some mail apps open every email.</p>
      {steps.map((step) => {
        const best = step.versions.filter((v) => v.active && v.sent > 0).sort((a, b) => b.replied / b.sent - a.replied / a.sent)[0];
        return (
          <div key={step.position} className="stack">
            <strong>Email {step.position + 1}: {step.subject || 'template'}</strong>
            <table>
              <thead><tr><th>Version</th><th className="num">Sent</th><th className="num">Replied</th><th className="num">Clicked</th><th className="num">Reply rate</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {step.versions.map((v) => (
                  <tr key={v.id || 'a'}>
                    <td className="wrap">
                      {v.label}{best && best === v && step.versions.length > 1 ? <> <span className="badge won">Leading</span></> : null}
                      {!v.active && <> <span className="badge">Paused</span></>}
                      {v.subject && <div className="muted">{v.subject}</div>}
                    </td>
                    <td className="num">{v.sent}</td>
                    <td className="num">{v.replied}</td>
                    <td className="num">{v.clicked}</td>
                    <td className="num">{rate(v)}</td>
                    <td>{v.id && <button disabled={busy} onClick={() => toggle(v)}>{v.active ? 'Pause' : 'Resume'}</button>}</td>
                  </tr>
                ))}
              </tbody>
            </table>
            {adding === step.position ? (
              <form className="stack" onSubmit={(e: FormEvent) => { e.preventDefault(); add(step.position); }}>
                <label>Subject<input value={subject} onChange={(e) => setSubject(e.target.value)} required maxLength={200} /></label>
                <label>Email<textarea rows={8} value={body} onChange={(e) => setBody(e.target.value)} required /></label>
                <p className="muted">You can use {'{{company}}'}, {'{{first_name}}'}, {'{{opener}}'} (the line Discovery wrote for them) and {'{{signal}}'}.</p>
                <div className="row-actions">
                  <button type="button" onClick={() => setAdding(null)}>Cancel</button>
                  <button className="primary" disabled={busy}>Add version</button>
                </div>
              </form>
            ) : step.versions.length < 6 && (
              <div><button onClick={() => { setAdding(step.position); setSubject(''); setBody(''); }}>Add a version</button></div>
            )}
          </div>
        );
      })}
    </div>
  );
}
