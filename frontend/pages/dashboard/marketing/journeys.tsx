import { FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc, rows } from '@/lib/db';
import { marketingPost } from '@/lib/marketingApi';
import { RFM_LABEL, dayText, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Journeys: automated, multi-step, cross-channel. Something starts it (a form, a segment, an event
// on your site or app, a purchase, or you), then emails, texts, waits and yes/no branches run by
// themselves every minute.

export default function Journeys() {
  return <AppShell><JourneysApp /></AppShell>;
}

type Step =
  | { type: 'email'; subject: string; text: string; button?: string; url?: string; best_time?: boolean }
  | { type: 'whatsapp'; template_id: string; values?: string[] }
  | { type: 'inapp'; title: string; text?: string; button?: string; url?: string }
  | { type: 'sms'; text: string }
  | { type: 'wait'; hours: number }
  | { type: 'branch'; if: string; value?: string; goto: number }
  | { type: 'exit' };
type Trigger = { type: 'form' | 'segment' | 'event' | 'purchase' | 'manual'; event?: string; page_id?: string; audience?: Record<string, any>; exit_on_purchase?: boolean };
type Journey = {
  id: string; name: string; status: 'draft' | 'active' | 'paused'; trigger: Trigger; steps: Step[];
  entered: number; active: number; finished: number; exited: number; per_step: Record<string, number> | null;
  email: { sent: number; opened: number; clicked: number } | null; updated_at: string;
};

const TRIGGERS: { key: Trigger['type']; label: string; line: string }[] = [
  { key: 'form', label: 'Fills in a form', line: 'Someone signs up on a landing page' },
  { key: 'event', label: 'Does something on your site or app', line: 'An event from the tracker, like signup or cart_abandoned' },
  { key: 'purchase', label: 'Buys something', line: 'A new invoice for them in Accounting' },
  { key: 'segment', label: 'Joins a segment', line: 'Fits a stage, score, RFM group or goes quiet (checked every 15 minutes)' },
  { key: 'manual', label: 'You add them', line: 'Paste emails or phone numbers' }
];
const CONDITIONS = [
  { key: 'opened', label: 'Opened an email in this journey', value: false },
  { key: 'clicked', label: 'Clicked an email in this journey', value: false },
  { key: 'customer', label: 'Has bought something', value: false },
  { key: 'event', label: 'Did this event since entering', value: true },
  { key: 'stage', label: 'Stage is', value: true },
  { key: 'score', label: 'Score is at least', value: true },
  { key: 'rfm', label: 'RFM group is', value: true }
];
const RECIPES: { name: string; trigger: Trigger; steps: Step[] }[] = [
  { name: 'Welcome series', trigger: { type: 'form' }, steps: [
    { type: 'email', subject: 'Welcome, {{first_name}}', text: 'Thanks for signing up. Here is what to do first.' },
    { type: 'wait', hours: 48 },
    { type: 'branch', if: 'opened', goto: 5 },
    { type: 'email', subject: 'Did you see this?', text: 'A quick reminder of what you can do with us.' },
    { type: 'wait', hours: 72 },
    { type: 'email', subject: 'Ready when you are', text: 'Reply to this email and we will help you get started.' }
  ] },
  { name: 'Abandoned cart', trigger: { type: 'event', event: 'cart_abandoned', exit_on_purchase: true }, steps: [
    { type: 'wait', hours: 1 },
    { type: 'email', subject: 'You left something behind', text: 'Your cart is saved. Finish your order whenever you like.', button: 'Back to my cart', url: 'https://' },
    { type: 'wait', hours: 24 },
    { type: 'sms', text: 'Hi {{first_name}}, your cart is still waiting. Reply STOP to opt out.' }
  ] },
  { name: 'Win back customers going quiet', trigger: { type: 'segment', audience: { rfm: ['at_risk', 'hibernating'] }, exit_on_purchase: true }, steps: [
    { type: 'email', subject: 'We miss you, {{first_name}}', text: 'It has been a while. Here is what is new since your last order.' },
    { type: 'wait', hours: 120 },
    { type: 'branch', if: 'clicked', goto: 5 },
    { type: 'email', subject: 'A thank-you for coming back', text: '{{offer_text}}', button: '{{offer_button}}', url: 'https://' }
  ] },
  { name: 'Thank you after a purchase', trigger: { type: 'purchase' }, steps: [
    { type: 'email', subject: 'Thank you for your order', text: 'We appreciate your business, {{first_name}}.' },
    { type: 'wait', hours: 24 * 7 },
    { type: 'email', subject: 'How did we do?', text: 'Tell us in one line how your order went.' }
  ] }
];

const triggerText = (t: Trigger) => {
  const base = TRIGGERS.find((x) => x.key === t.type)?.label || t.type;
  return t.type === 'event' && t.event ? `${base}: ${t.event}` : base;
};
const stepText = (s: Step, i: number) => {
  switch (s.type) {
    case 'email': return `Email: ${s.subject}`;
    case 'sms': return `Text: ${s.text.slice(0, 50)}`;
    case 'whatsapp': return 'WhatsApp template message';
    case 'inapp': return `In-app message: ${s.title}`;
    case 'wait': return `Wait ${s.hours >= 24 && s.hours % 24 === 0 ? `${s.hours / 24} day${s.hours === 24 ? '' : 's'}` : `${s.hours} hour${s.hours === 1 ? '' : 's'}`}`;
    case 'branch': return `If ${CONDITIONS.find((c) => c.key === s.if)?.label.toLowerCase() || s.if}${s.value ? ` ${s.value}` : ''} → go to step ${s.goto}, otherwise step ${i + 2}`;
    case 'exit': return 'Leave the journey';
  }
};

function JourneysApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [list, setList] = useState<Journey[] | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Partial<Journey> | null>(null);
  const [peek, setPeek] = useState<Journey | null>(null);
  const { busy, run } = useSubmit();
  const [q, setQ] = useState('');
  const [view, setView] = useState<'all' | 'active' | 'paused' | 'draft'>('all');

  const load = useCallback(async () => {
    try { setList(await rpc<Journey[]>('marketing', 'journey_list')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); const t = setInterval(load, 30000); return () => clearInterval(t); }, [load]);

  const setStatus = (j: Journey, status: Journey['status']) => run(async () => {
    try {
      await rpc('marketing', 'journey_status', { p_id: j.id, p_status: status });
      toast.success(status === 'active' ? 'Journey started' : 'Journey paused', { detail: status === 'active' ? 'People who qualify from now on go in. It runs every minute.' : 'Nobody moves until you start it again.' });
      load();
    } catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });

  const all = list || [];
  const kind = (j: Journey) => (j.status === 'active' ? 'active' : j.status === 'paused' ? 'paused' : 'draft');
  const term = q.trim().toLowerCase();
  const matches = all.filter((j) => !term || j.name.toLowerCase().includes(term));
  const shown = matches.filter((j) => view === 'all' || kind(j) === view);
  const countOf = (v: typeof view) => matches.filter((j) => v === 'all' || kind(j) === v).length;
  const inNow = all.reduce((n, j) => n + (j.active || 0), 0);
  // People sitting in a paused journey go nowhere until someone starts it again.
  const stuck = all.filter((j) => j.status === 'paused' && j.active > 0);

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead title="Journeys" line="Automatic, multi-step messages across email, SMS, WhatsApp and in-app. Something starts it, then waits, branches and messages run on their own.">
        {canEdit && <button className="primary" onClick={() => setEditing({ name: '', trigger: { type: 'form' }, steps: [] })}>New journey</button>}
      </PageHead>
      {error ? <ErrorNotice title="Journeys didn’t load" message={error} onRetry={load} />
        : !list ? <div aria-busy="true"><SkeletonTable rows={3} columns={5} /></div>
        : list.length === 0 ? (
          <div className="stack">
            <div className="card"><EmptyState icon="inbox" title="No journeys yet" line="Start from one of these or build your own." /></div>
            <div className={m.grid}>{RECIPES.map((r) => (
              <div key={r.name} className="card"><div className={m.fields}>
                <strong>{r.name}</strong><span className="muted small">{triggerText(r.trigger)} · {r.steps.length} steps</span>
                <ol className="small">{r.steps.map((s, i) => <li key={i}>{stepText(s, i)}</li>)}</ol>
                {canEdit && <button onClick={() => setEditing({ name: r.name, trigger: r.trigger, steps: r.steps })}>Use this</button>}
              </div></div>
            ))}</div>
          </div>
        ) : (<>
          <div className="stats">
            <Stat label="People in a journey now" value={inNow.toLocaleString()} note={`Across ${all.filter((j) => j.status === 'active').length} running journeys`} />
            <Stat label="Paused with people waiting" value={stuck.length.toLocaleString()} tone={stuck.length ? 'warn' : 'good'}
              note={stuck.length ? 'They don’t move until you start it again' : 'Nobody is stuck'} />
            <Stat label="Finished" value={all.reduce((n, j) => n + (j.finished || 0), 0).toLocaleString()} note="Went through every step" />
          </div>
          {stuck.length > 0 && (
            <section className="card" aria-labelledby="jr-next">
              <h2 id="jr-next" className={m.title}>Needs your attention</h2>
              <ul className={m.attention}>
                {stuck.map((j) => (
                  <li key={j.id}><span><span className="badge warn">Paused</span> <strong>{j.name}</strong>: {j.active.toLocaleString()} people are waiting in it.</span>
                    {canEdit && <button type="button" className="ghost" disabled={busy} onClick={() => setStatus(j, 'active')}>Start again<span className="sr-only">: {j.name}</span></button>}</li>
                ))}
              </ul>
            </section>
          )}
          <div className={m.toolbar}>
            <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search journeys" aria-label="Search journeys" />
            <Segmented label="Filter journeys by status" value={view} onChange={setView} options={[
              { value: 'all', label: `All ${countOf('all')}` }, { value: 'active', label: `Running ${countOf('active')}` },
              { value: 'paused', label: `Paused ${countOf('paused')}` }, { value: 'draft', label: `Drafts ${countOf('draft')}` }
            ]} />
          </div>
          <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'journey' : 'journeys'} shown</p>
          {shown.length === 0 ? (
            <div className="card"><EmptyState compact icon="inbox" title="No journeys match" line="Nothing fits this search and status."
              action={{ label: 'Clear filters', onClick: () => { setQ(''); setView('all'); } }} /></div>
          ) : (
          <div className="card table-wrap"><table>
            <caption className="sr-only">Journeys</caption>
            <thead><tr><th scope="col">Journey</th><th scope="col" className={m.hideSm}>Starts when</th><th scope="col">In it now</th><th scope="col" className={m.hideSm}>Finished</th><th scope="col" className={m.hideSm}>Email opens</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
            <tbody>{shown.map((j) => (
              <tr key={j.id} {...rowOpener(() => setPeek(j))} tabIndex={0} aria-label={`Open ${j.name}`}>
                <td><strong>{j.name}</strong><div className="muted small"><span className={`badge ${j.status === 'active' ? 'paid' : j.status === 'paused' ? 'cancelled' : 'draft'}`}>{j.status === 'active' ? 'Running' : j.status === 'paused' ? 'Paused' : 'Draft'}</span> · {j.steps.length} steps</div></td>
                <td className={`small ${m.hideSm}`}>{triggerText(j.trigger)}</td>
                <td className="num">{j.active.toLocaleString()}<div className="muted small">{j.entered.toLocaleString()} entered</div></td>
                <td className={m.hideSm}>{j.finished.toLocaleString()}<div className="muted small">{j.exited} left early</div></td>
                <td className={m.hideSm}>{j.email?.sent ? pctText(j.email.opened, j.email.sent) : '-'}<div className="muted small">{j.email?.sent || 0} sent</div></td>
                <td className="row-actions" onClick={(e) => e.stopPropagation()}>
                  {canEdit && (j.status === 'active'
                    ? <button className="small ghost" disabled={busy} onClick={() => setStatus(j, 'paused')}>Pause</button>
                    : <button className="small" disabled={busy} onClick={() => setStatus(j, 'active')}>Start</button>)}
                  {canEdit && <button className="small ghost" onClick={() => setEditing(j)} aria-label={`Edit ${j.name}`}>Edit</button>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
          )}
        </>)}
      <p className={m.hint}>Emails use {'{{first_name}}'}, {'{{company}}'} and the Personalize tokens ({'{{offer_headline}}'} …). Texts only go to numbers that opted in to SMS. Starting a journey never pulls in people from before it started.</p>
      {editing && <Editor journey={editing} onClose={() => setEditing(null)} onDone={() => { setEditing(null); load(); }} />}
      {peek && <JourneyDrawer journey={peek} onClose={() => setPeek(null)} onChanged={load} />}
    </div>
  );
}

function blankStep(type: Step['type'], n: number): Step {
  if (type === 'email') return { type, subject: '', text: '' };
  if (type === 'sms') return { type, text: '' };
  if (type === 'whatsapp') return { type, template_id: '' };
  if (type === 'inapp') return { type, title: '' };
  if (type === 'wait') return { type, hours: 24 };
  if (type === 'branch') return { type, if: 'opened', goto: n + 2 };
  return { type: 'exit' };
}

function Editor({ journey, onClose, onDone }: { journey: Partial<Journey>; onClose: () => void; onDone: () => void }) {
  const [name, setName] = useState(journey.name || '');
  const [trigger, setTrigger] = useState<Trigger>(journey.trigger || { type: 'form' });
  const [steps, setSteps] = useState<Step[]>(journey.steps || []);
  const [error, setError] = useState('');
  const [ask, setAsk] = useState('');
  const [templates, setTemplates] = useState<{ id: string; name: string; body: string }[]>([]);
  const { busy, run } = useSubmit();
  useEffect(() => { rows('marketing', 'wa_templates').then((t) => setTemplates(t as any), () => setTemplates([])); }, []);
  const draft = () => run(async () => {
    try {
      const out = await marketingPost<{ name: string; trigger: Trigger; steps: Step[] }>('/api/marketing/assistant', { kind: 'journey', prompt: ask });
      if (!name) setName(out.name);
      setTrigger(out.trigger); setSteps(out.steps); setError('');
      toast.success('Draft ready', { detail: 'Check every step before you save.' });
    } catch (err: any) { setError(err.message); }
  });
  const set = (i: number, patch: Partial<Step>) => setSteps(steps.map((s, k) => (k === i ? ({ ...s, ...patch } as Step) : s)));
  const move = (i: number, d: number) => { const n = [...steps]; const [x] = n.splice(i, 1); n.splice(i + d, 0, x); setSteps(n); };
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'journey_save', { p_id: journey.id || null, p_data: { name, trigger, steps } });
        toast.success('Journey saved', { detail: journey.status === 'active' ? 'Changes apply to the next step each person reaches.' : 'Press Start when it’s ready.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  const aud = trigger.audience || {};
  return (
    <Modal title={journey.id ? 'Edit journey' : 'New journey'} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <div className={m.block}>
          <label>Describe it and let AI draft it<textarea rows={2} value={ask} onChange={(e) => setAsk(e.target.value)} placeholder="Win back customers who haven’t bought in 90 days: email, wait 3 days, text if they didn’t open" /></label>
          <div className={m.row}><button type="button" className="small" disabled={busy || ask.trim().length < 4} onClick={draft}>Draft with AI</button><span className={m.hint}>Replaces the steps below. Nothing is saved until you press Save.</span></div>
        </div>
        <label>Name<input value={name} onChange={(e) => setName(e.target.value)} required maxLength={150} /></label>
        <fieldset className={m.fields}><legend className="stat-label">Starts when someone…</legend>
          {TRIGGERS.map((t) => (
            <label key={t.key} className={m.check}><input type="radio" name="trigger" checked={trigger.type === t.key} onChange={() => setTrigger({ ...trigger, type: t.key })} />
              <span>{t.label} <span className="muted small">· {t.line}</span></span></label>
          ))}
          {trigger.type === 'event' && <label>Event name<input value={trigger.event || ''} onChange={(e) => setTrigger({ ...trigger, event: e.target.value })} placeholder="signup, cart_abandoned, trial_started" required /></label>}
          {trigger.type === 'segment' && <div className={m.block}>
            <div className={m.row}>{['champions', 'loyal', 'new_customer', 'needs_attention', 'at_risk', 'hibernating'].map((r) => (
              <label key={r} className={m.check}><input type="checkbox" checked={!!aud.rfm?.includes(r)}
                onChange={() => setTrigger({ ...trigger, audience: { ...aud, rfm: aud.rfm?.includes(r) ? aud.rfm.filter((x: string) => x !== r) : [...(aud.rfm || []), r] } })} />{RFM_LABEL[r]}</label>
            ))}</div>
            <div className={m.row}>{['new', 'engaged', 'lead', 'customer', 'dormant'].map((s) => (
              <label key={s} className={m.check}><input type="checkbox" checked={!!aud.stages?.includes(s)}
                onChange={() => setTrigger({ ...trigger, audience: { ...aud, stages: aud.stages?.includes(s) ? aud.stages.filter((x: string) => x !== s) : [...(aud.stages || []), s] } })} />{s}</label>
            ))}</div>
            <div className={m.row}>
              <label className={m.grow}>Quiet for at least (days)<input type="number" min={0} value={aud.inactive_days || 0} onChange={(e) => setTrigger({ ...trigger, audience: { ...aud, inactive_days: Number(e.target.value) } })} /></label>
              <label className={m.grow}>Score at least<input type="number" min={0} max={100} value={aud.min_score || 0} onChange={(e) => setTrigger({ ...trigger, audience: { ...aud, min_score: Number(e.target.value) } })} /></label>
            </div>
          </div>}
          <label className={m.check}><input type="checkbox" checked={!!trigger.exit_on_purchase} onChange={(e) => setTrigger({ ...trigger, exit_on_purchase: e.target.checked })} />Goal: stop as soon as they buy something</label>
        </fieldset>

        <fieldset className={m.fields}><legend className="stat-label">Steps</legend>
          {steps.map((s, i) => (
            <div key={i} className={m.block}>
              <div className={m.blockHead}>
                <strong>Step {i + 1} · {s.type === 'email' ? 'Email' : s.type === 'sms' ? 'Text' : s.type === 'whatsapp' ? 'WhatsApp' : s.type === 'inapp' ? 'In-app' : s.type === 'wait' ? 'Wait' : s.type === 'branch' ? 'Yes / no' : 'Exit'}</strong>
                {i > 0 && <button type="button" className="small ghost" onClick={() => move(i, -1)} aria-label="Move up">↑</button>}
                {i < steps.length - 1 && <button type="button" className="small ghost" onClick={() => move(i, 1)} aria-label="Move down">↓</button>}
                <button type="button" className="small ghost" onClick={() => setSteps(steps.filter((_, k) => k !== i))}>Remove</button>
              </div>
              {s.type === 'email' && <>
                <label>Subject<input value={s.subject} onChange={(e) => set(i, { subject: e.target.value })} maxLength={200} /></label>
                <label>Message<textarea rows={3} value={s.text} onChange={(e) => set(i, { text: e.target.value })} /></label>
                <div className={m.row}>
                  <label className={m.grow}>Button (optional)<input value={s.button || ''} onChange={(e) => set(i, { button: e.target.value })} /></label>
                  <label className={m.grow}>Link<input value={s.url || ''} onChange={(e) => set(i, { url: e.target.value })} placeholder="https://" /></label>
                </div>
                <label className={m.check}><input type="checkbox" checked={!!s.best_time} onChange={(e) => set(i, { best_time: e.target.checked })} />Send at the hour each person usually opens email</label>
                <span className={m.hint}>{'{{recommendations}}'} puts in three products picked for them from what similar customers bought.</span>
              </>}
              {s.type === 'whatsapp' && <>
                <label>Approved template<select value={s.template_id} onChange={(e) => set(i, { template_id: e.target.value })}>
                  <option value="">Pick one</option>{templates.map((t) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
                {templates.length === 0 && <span className={m.hint}>Add and get a template approved under Marketing → WhatsApp first.</span>}
                <label>Template values (one per line, in order)<textarea rows={2} value={(s.values || []).join('\n')} onChange={(e) => set(i, { values: e.target.value.split('\n') })} /></label>
              </>}
              {s.type === 'inapp' && <>
                <label>Title<input value={s.title} onChange={(e) => set(i, { title: e.target.value })} maxLength={200} /></label>
                <label>Message<textarea rows={2} value={s.text || ''} onChange={(e) => set(i, { text: e.target.value })} /></label>
                <div className={m.row}>
                  <label className={m.grow}>Button<input value={s.button || ''} onChange={(e) => set(i, { button: e.target.value })} /></label>
                  <label className={m.grow}>Link<input value={s.url || ''} onChange={(e) => set(i, { url: e.target.value })} placeholder="https://" /></label>
                </div>
                <span className={m.hint}>Shows as a card the next time they open your site or app (needs the tracker from Behaviour).</span>
              </>}
              {s.type === 'sms' && <label>Text<textarea rows={2} maxLength={1000} value={s.text} onChange={(e) => set(i, { text: e.target.value })} /><span className={m.hint}>{s.text.length} characters</span></label>}
              {s.type === 'wait' && <div className={m.row}>
                <label className={m.grow}>Wait<input type="number" min={1} value={s.hours >= 24 && s.hours % 24 === 0 ? s.hours / 24 : s.hours}
                  onChange={(e) => set(i, { hours: Number(e.target.value) * (s.hours >= 24 && s.hours % 24 === 0 ? 24 : 1) })} /></label>
                <label className={m.grow}>&nbsp;<select value={s.hours >= 24 && s.hours % 24 === 0 ? 'days' : 'hours'}
                  onChange={(e) => set(i, { hours: e.target.value === 'days' ? Math.max(1, Math.round(s.hours / 24)) * 24 : Math.max(1, s.hours / 24) })}>
                  <option value="hours">hours</option><option value="days">days</option></select></label>
              </div>}
              {s.type === 'branch' && <>
                <label>If they…<select value={s.if} onChange={(e) => set(i, { if: e.target.value, value: '' })}>
                  {CONDITIONS.map((c) => <option key={c.key} value={c.key}>{c.label}</option>)}</select></label>
                {CONDITIONS.find((c) => c.key === s.if)?.value && (
                  s.if === 'rfm' ? <label>Group<select value={s.value || ''} onChange={(e) => set(i, { value: e.target.value })}>
                    <option value="">Pick one</option>{Object.entries(RFM_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select></label>
                  : s.if === 'stage' ? <label>Stage<select value={s.value || ''} onChange={(e) => set(i, { value: e.target.value })}>
                    <option value="">Pick one</option>{['new', 'engaged', 'lead', 'customer', 'dormant'].map((x) => <option key={x}>{x}</option>)}</select></label>
                  : <label>{s.if === 'score' ? 'Score' : 'Event name'}<input value={s.value || ''} onChange={(e) => set(i, { value: e.target.value })} /></label>
                )}
                <label>…then go to step<input type="number" min={1} max={steps.length + 1} value={s.goto} onChange={(e) => set(i, { goto: Number(e.target.value) })} />
                  <span className={m.hint}>Otherwise they carry on to step {i + 2}. Step {steps.length + 1} means “finish”.</span></label>
              </>}
            </div>
          ))}
          <div className={m.adders}>
            {(['email', 'sms', 'whatsapp', 'inapp', 'wait', 'branch', 'exit'] as const).map((t) => (
              <button key={t} type="button" className="small" onClick={() => setSteps([...steps, blankStep(t, steps.length)])}>
                + {t === 'email' ? 'Email' : t === 'sms' ? 'Text' : t === 'whatsapp' ? 'WhatsApp' : t === 'inapp' ? 'In-app' : t === 'wait' ? 'Wait' : t === 'branch' ? 'Yes / no' : 'Exit'}</button>
            ))}
          </div>
        </fieldset>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}


function JourneyDrawer({ journey, onClose, onChanged }: { journey: Journey; onClose: () => void; onChanged: () => void }) {
  const account = useAccount();
  const [people, setPeople] = useState<any[] | null>(null);
  const [add, setAdd] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => {
    try { setPeople(await rpc('marketing', 'journey_people', { p_id: journey.id })); } catch { setPeople([]); }
  }, [journey.id]);
  useEffect(() => { load(); }, [load]);
  const enroll = () => run(async () => {
    try {
      const n = await rpc<number>('marketing', 'journey_enroll', { p_id: journey.id, p_people: add });
      toast.success(`${n} added`, { detail: 'They start within a minute.' }); setAdd(''); load(); onChanged();
    } catch (err: any) { toast.error('Couldn’t add them', { detail: err.message }); }
  });
  const remove = () => run(async () => {
    if (!(await confirmDialog(`Delete “${journey.name}”? Everyone in it stops and its history is removed.`))) return;
    try { await rpc('marketing', 'journey_delete', { p_id: journey.id }); toast.info('Deleted'); onClose(); onChanged(); }
    catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });
  return (
    <Drawer open title={journey.name} subtitle={triggerText(journey.trigger)} onClose={onClose}
      footer={account?.canEdit !== false ? <button className="ghost" onClick={remove} disabled={busy}>Delete journey</button> : undefined}>
      <h3 className={m.title}>Steps <span className="muted">people who reached each one</span></h3>
      <ol className="small">{journey.steps.map((s, i) => <li key={i}>{stepText(s, i)} <strong>· {journey.per_step?.[String(i)] || 0}</strong></li>)}</ol>
      {journey.status === 'active' && account?.canEdit !== false && <div className={m.fields}>
        <label>Add people (emails or phone numbers)<textarea rows={2} value={add} onChange={(e) => setAdd(e.target.value)} /></label>
        <button className="small" disabled={busy || !add.trim()} onClick={enroll}>Add to journey</button>
      </div>}
      <h3 className={m.title}>People <span className="muted">latest 100</span></h3>
      {!people ? <SkeletonTable rows={3} columns={2} /> : people.length === 0 ? <p className="muted small">Nobody yet.</p> : people.map((p) => (
        <div key={p.person_key} className={m.block}>
          <div className={m.blockHead}><strong>{p.name || p.person_key}</strong><span className="muted small">{p.status === 'active' ? `At step ${Number(p.node_id) + 1}` : p.status === 'done' ? 'Finished' : 'Left'} · {dayText(p.created_at)}</span></div>
          {p.history && <div className="small muted">{p.history.map((h: any) => `${h.step}: ${h.outcome}`).join(' · ')}</div>}
        </div>
      ))}
    </Drawer>
  );
}
