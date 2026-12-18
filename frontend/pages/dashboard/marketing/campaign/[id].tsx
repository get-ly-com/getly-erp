import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AbTestCard, { AbTest } from '@/components/AbTestCard';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Stat from '@/components/ui/Stat';
import EmptyState from '@/components/EmptyState';
import Icon from '@/components/Icon';
import MarketingNav from '@/components/MarketingNav';
import { BarChart, CompareBars } from '@/components/ui/DataViz';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { isUuid } from '@/lib/api';
import { rpc } from '@/lib/db';
import { Audience, CAMPAIGN_STATUS, EmailBlock, SEND_STATUS, Stats, dateTimeText, pct, pctText } from '@/lib/marketing';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function CampaignPage() {
  return <AppShell><CampaignApp /></AppShell>;
}

type Campaign = {
  id: string; name: string; status: string; subject: string | null; preheader: string | null; from_name: string | null;
  blocks: EmailBlock[]; audience: Audience; utm_campaign: string | null; cost: number; scheduled_at: string | null;
  started_at: string | null; sent_at: string | null; problem: string | null; test_sent_at: string | null;
};
type Detail = {
  campaign: Campaign; stats: Stats; links: { url: string; label: string; clicks: number; people: number }[];
  recent: { address: string; name: string | null; status: string; sent_at: string | null; opened_at: string | null; clicked_at: string | null; unsubscribed_at: string | null; bounced_at: string | null; last_error: string | null }[];
  tags: { id: string; name: string }[]; email_connected: boolean; is_demo: boolean; address: string | null; from_name: string; me: string | null;
};
type Form = { name: string; subject: string; preheader: string; from_name: string; blocks: EmailBlock[]; audience: Audience; utm_campaign: string; cost: string };
type Reach = { reachable: number; suppressed: number; sample: { name: string; email: string; kind: string }[] };

const toForm = (c: Campaign): Form => ({
  name: c.name, subject: c.subject || '', preheader: c.preheader || '', from_name: c.from_name || '', blocks: c.blocks || [],
  audience: c.audience && Object.keys(c.audience).length ? c.audience : { source: 'all' }, utm_campaign: c.utm_campaign || '', cost: String(c.cost ?? 0)
});

const BLOCK_LABEL: Record<EmailBlock['type'], string> = { heading: 'Heading', text: 'Text', image: 'Image', button: 'Button', divider: 'Divider' };
const NEW_BLOCK: Record<EmailBlock['type'], EmailBlock> = {
  heading: { type: 'heading', text: '' },
  text: { type: 'text', text: '' },
  image: { type: 'image', url: '', alt: '' },
  button: { type: 'button', label: 'Find out more', url: '' },
  divider: { type: 'divider' }
};

function useDebounced<T>(value: T, ms: number) {
  const [now, setNow] = useState(value);
  useEffect(() => {
    const timer = setTimeout(() => setNow(value), ms);
    return () => clearTimeout(timer);
  }, [value, ms]);
  return now;
}

function CampaignApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' ? router.query.id : '';
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [detail, setDetail] = useState<Detail | null>(null);
  const [form, setForm] = useState<Form | null>(null);
  const [dirty, setDirty] = useState(false);
  const [error, setError] = useState('');
  const [scheduling, setScheduling] = useState(false);
  const [ab, setAb] = useState<AbTest | null>(null);
  const [abKey, setAbKey] = useState(0);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    if (!isUuid(id)) { setError('Campaign not found'); return; }
    try {
      const d = await rpc<Detail>('marketing', 'campaign_detail', { p_id: id });
      setDetail(d);
      setForm(toForm(d.campaign));
      setDirty(false);
      setError('');
    } catch (err: any) { setError(err.message); }
  }, [id]);
  useEffect(() => { if (router.isReady) load(); }, [router.isReady, load]);

  const set = (patch: Partial<Form>) => { setForm((now) => (now ? { ...now, ...patch } : now)); setDirty(true); };

  const save = async (quiet = false) => {
    if (!form || !detail) return false;
    try {
      await rpc('marketing', 'save_campaign', { p_id: detail.campaign.id, p_data: form });
      setDirty(false);
      if (!quiet) toast.success('Saved');
      return true;
    } catch (err: any) {
      toast.error('Couldn’t save', { detail: err.message });
      return false;
    }
  };

  const status = detail?.campaign.status || 'draft';
  const editable = canEdit && (status === 'draft' || status === 'scheduled');
  const [kitLock, setKitLock] = useState<KitLock | null>(null);
  useEffect(() => {
    let live = true;
    if (!id) return;
    rpc<KitLock | null>('marketing', 'kit_lock_of', { p_campaign: id })
      .then((r) => { if (live) setKitLock(r); })
      .catch(() => { /* not a kit draft, or kits not set up */ });
    return () => { live = false; };
  }, [id]);

  const sendTest = () => run(async () => {
    if (dirty && !(await save(true))) return;
    try {
      const result = await rpc<{ to: string }>('marketing', 'send_test', { p_id: detail!.campaign.id });
      toast.success('Test on its way', { detail: `Sent to ${result.to}. It arrives within a couple of minutes.` });
      load();
    } catch (err: any) { toast.error('The test didn’t go out', { detail: err.message }); }
  });

  const stop = () => run(async () => {
    const sending = status === 'sending';
    if (sending && !(await confirmDialog('Stop this campaign? People who haven’t been sent it yet won’t get it.'))) return;
    try {
      await rpc('marketing', 'cancel_campaign', { p_id: detail!.campaign.id });
      toast.info(sending ? 'Campaign stopped' : 'Back to draft', { detail: sending ? 'Nothing more will be sent.' : 'It won’t go out until you schedule it again.' });
      load();
    } catch (err: any) { toast.error('Couldn’t stop it', { detail: err.message }); }
  });

  const duplicate = () => run(async () => {
    try {
      const copy = await rpc<string>('marketing', 'duplicate_campaign', { p_id: detail!.campaign.id });
      toast.success('Copy made', { detail: 'You are now editing the copy.' });
      router.push(`/dashboard/marketing/campaign/${copy}`);
    } catch (err: any) { toast.error('Couldn’t copy it', { detail: err.message }); }
  });

  const remove = () => run(async () => {
    if (!(await confirmDialog('Delete this draft?'))) return;
    try {
      await rpc('marketing', 'delete_campaign', { p_id: detail!.campaign.id });
      toast.info('Draft deleted');
      router.push('/dashboard/marketing');
    } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });

  if (error) return <div className="stack"><MarketingNav /><ErrorNotice title="This campaign didn’t load" message={error} onRetry={load} /><p className="small"><Link href="/dashboard/marketing">Back to campaigns</Link></p></div>;
  if (!detail || !form) return <div className="stack" aria-busy="true"><MarketingNav /><Skeleton height={36} width="40%" /><div className={m.editor}><SkeletonTable rows={6} columns={2} /><Skeleton height={480} radius={12} /></div></div>;

  const c = detail.campaign;
  const st = CAMPAIGN_STATUS[status] || CAMPAIGN_STATUS.draft;
  const blocked = detail.is_demo || !detail.email_connected;

  return (
    <div className="stack">
      <MarketingNav />
      <PageHead
        title={<span className={m.row}>{form.name || 'Untitled campaign'} <span className={`badge ${st.badge}`}>{st.label}</span></span>}
        line={status === 'scheduled' ? `Goes out ${dateTimeText(c.scheduled_at)}` : status === 'sent' || status === 'cancelled' ? `Sent ${dateTimeText(c.sent_at || c.started_at)}` : status === 'sending' ? 'Going out now, within your daily limit' : 'Draft. Only you and your team can see it.'}>
        <Link href="/dashboard/marketing" className="button ghost">All campaigns</Link>
        {canEdit && <button onClick={duplicate} disabled={busy}>Duplicate</button>}
        {canEdit && status === 'draft' && <button className="ghost" onClick={remove} disabled={busy}>Delete</button>}
        {canEdit && (status === 'scheduled' || status === 'sending') && <button onClick={stop} disabled={busy}>{status === 'sending' ? 'Stop sending' : 'Unschedule'}</button>}
        {editable && <button onClick={() => save()} disabled={busy || !dirty}>{dirty ? 'Save' : 'Saved'}</button>}
        {editable && <button onClick={sendTest} disabled={busy || blocked} title={blocked ? 'Email can’t be sent from here yet' : `Sends a copy to ${detail.me || 'you'}`}>Send a test</button>}
        {editable && <button className="primary" onClick={() => setScheduling(true)} disabled={busy}>{status === 'scheduled' ? 'Change time' : 'Schedule or send'}</button>}
        {editable && status === 'draft' && <ApprovalAsk id={c.id} dirty={dirty} />}
      </PageHead>
      <p className="sr-only" role="status" aria-live="polite">{st.label}</p>

      {c.problem && <p className="notice">{c.problem}</p>}
      {detail.is_demo && editable && <p className="notice">This is the demo account, so it can’t send. Everything else works, and the preview shows exactly what people would get.</p>}
      {!detail.is_demo && !detail.email_connected && editable && <p className="notice">Email sending isn’t connected for this workspace yet. <Link href="/dashboard/marketing/settings">See what’s needed</Link></p>}

      {(status === 'sending' || status === 'sent' || status === 'cancelled') && <Results detail={detail} />}

      <div className={m.editor}>
        <div className="stack">
          <section className="card">
            <h3 className={m.title}>The email</h3>
            <fieldset disabled={!editable} className={m.fields}>
              <label>Campaign name<input value={form.name} maxLength={150} onChange={(e) => set({ name: e.target.value })} /></label>
              <label>Subject line<input disabled={!!kitLock} value={form.subject} maxLength={200} placeholder="What people see in their inbox" onChange={(e) => set({ subject: e.target.value })} /></label>
              <label>Preview line<input disabled={!!kitLock} value={form.preheader} maxLength={200} placeholder="The short line shown after the subject" onChange={(e) => set({ preheader: e.target.value })} /></label>
              <label>From name<input value={form.from_name} maxLength={100} placeholder={detail.from_name} onChange={(e) => set({ from_name: e.target.value })} /></label>
            </fieldset>
          </section>

          <section className="card">
            <h3 className={m.title}>Content <span className="muted small">Type {'{{first_name}}'} to greet each person by name.</span></h3>
            <BlockEditor blocks={form.blocks} disabled={!editable} lock={kitLock} onChange={(blocks) => set({ blocks })} />
          </section>

          {!kitLock && <AbTestCard campaignId={c.id} subjectA={form.subject} blocksA={form.blocks} canEdit={canEdit} refreshKey={abKey} onState={setAb}
            editor={(blocks, onChange) => <BlockEditor blocks={blocks} disabled={!editable} onChange={onChange} />} />}

          <AudienceCard form={form} tags={detail.tags} disabled={!editable} onChange={(audience) => set({ audience })} />

          <section className="card">
            <h3 className={m.title}>Tracking <span className="muted small">For the attribution report</span></h3>
            <fieldset disabled={!canEdit} className={m.fields}>
              <label>Campaign tag
                <input value={form.utm_campaign} maxLength={100} placeholder="made from the name" onChange={(e) => set({ utm_campaign: e.target.value })} />
                <span className={m.hint}>Added to every link as utm_campaign, so sign-ups and sales can be traced back to this email.</span>
              </label>
              <label>What it cost<input type="number" min="0" step="0.01" value={form.cost} onChange={(e) => set({ cost: e.target.value })} />
                <span className={m.hint}>Design, list or tool costs. Used for return on spend.</span></label>
            </fieldset>
            {canEdit && !editable && dirty && <div className="form-actions"><button className="primary" onClick={() => run(() => save())}>Save</button></div>}
          </section>
        </div>

        <div className={m.sticky}>
          <Preview form={form} />
        </div>
      </div>

      {scheduling && <ScheduleModal detail={detail} form={form} dirty={dirty} save={save} ab={!!ab?.enabled && (ab.stage === 'ready' || ab.stage === 'waiting')}
        onClose={() => setScheduling(false)} onDone={() => { load(); setAbKey((n) => n + 1); }} />}
    </div>
  );
}

type KitLock = { start: number; count: number; total: number; brand: string | null };

function BlockEditor({ blocks, disabled, onChange, lock }: { blocks: EmailBlock[]; disabled: boolean; onChange: (blocks: EmailBlock[]) => void; lock?: KitLock | null }) {
  // In a partner kit draft the brand's blocks are read-only and nothing can be added, removed or moved.
  const locked = (i: number) => !!lock && i >= lock.start && i < lock.start + lock.count;
  const fixed = disabled || !!lock;
  const update = (index: number, patch: Partial<EmailBlock>) => onChange(blocks.map((b, i) => (i === index ? ({ ...b, ...patch } as EmailBlock) : b)));
  const move = (index: number, by: number) => {
    const next = [...blocks];
    const [item] = next.splice(index, 1);
    next.splice(index + by, 0, item);
    onChange(next);
  };
  return (
    <div className={m.blocks}>
      {blocks.length === 0 && <p className="muted" style={{ margin: 0 }}>Add a heading and some text to start.</p>}
      {blocks.map((b, i) => (
        <div key={i} className={m.block}>
          <div className={m.blockHead}>
            <strong>{BLOCK_LABEL[b.type]}</strong>
            {locked(i) && <span className="muted small">From {lock?.brand || 'your brand'}, can’t be changed</span>}
            {!fixed && <>
              <button type="button" className="ghost small" onClick={() => move(i, -1)} disabled={i === 0} aria-label="Move up">Up</button>
              <button type="button" className="ghost small" onClick={() => move(i, 1)} disabled={i === blocks.length - 1} aria-label="Move down">Down</button>
              <button type="button" className="ghost small" onClick={() => onChange(blocks.filter((_, n) => n !== i))} aria-label="Remove block"><Icon name="x" size={14} /></button>
            </>}
          </div>
          <fieldset disabled={disabled || locked(i)} className={m.fields}>
            {b.type === 'heading' && <input aria-label="Heading" value={b.text} maxLength={300} onChange={(e) => update(i, { text: e.target.value })} placeholder="Heading" />}
            {b.type === 'text' && <textarea aria-label="Text" rows={5} value={b.text} maxLength={5000} onChange={(e) => update(i, { text: e.target.value })} placeholder="Write a paragraph. Leave a blank line between paragraphs." />}
            {b.type === 'image' && <>
              <label>Image address<input value={b.url} onChange={(e) => update(i, { url: e.target.value })} placeholder="https://..." /></label>
              <label>Describe the image<input value={b.alt || ''} maxLength={200} onChange={(e) => update(i, { alt: e.target.value })} placeholder="For people who can’t see it" /></label>
              <label>Link (optional)<input value={b.link || ''} onChange={(e) => update(i, { link: e.target.value })} placeholder="https://..." /></label>
            </>}
            {b.type === 'button' && <>
              <label>Button text<input value={b.label} maxLength={60} onChange={(e) => update(i, { label: e.target.value })} /></label>
              <label>Goes to<input value={b.url} onChange={(e) => update(i, { url: e.target.value })} placeholder="https://..." /></label>
            </>}
            {b.type === 'divider' && <div className={m.divider} />}
          </fieldset>
        </div>
      ))}
      {!fixed && (
        <div className={m.adders}>
          <span className="muted small" style={{ alignSelf: 'center' }}>Add</span>
          {(Object.keys(NEW_BLOCK) as EmailBlock['type'][]).map((type) => (
            <button key={type} type="button" className="small" onClick={() => onChange([...blocks, { ...NEW_BLOCK[type] }])}><Icon name="plus" size={14} /> {BLOCK_LABEL[type]}</button>
          ))}
        </div>
      )}
    </div>
  );
}

const SOURCES: { key: NonNullable<Audience['source']>; label: string }[] = [
  { key: 'all', label: 'Contacts and leads' }, { key: 'contacts', label: 'Contacts only' }, { key: 'leads', label: 'Open leads only' }
];
const STAGES = [{ key: 'lead', label: 'Leads' }, { key: 'contact', label: 'Contacts' }, { key: 'customer', label: 'Customers' }];

function AudienceCard({ form, tags, disabled, onChange }: { form: Form; tags: { id: string; name: string }[]; disabled: boolean; onChange: (a: Audience) => void }) {
  const audience = form.audience;
  const debounced = useDebounced(audience, 350);
  const [reach, setReach] = useState<Reach | null>(null);
  const [error, setError] = useState('');
  useEffect(() => {
    let live = true;
    rpc<Reach>('marketing', 'audience_count', { p_filters: debounced })
      .then((r) => { if (live) { setReach(r); setError(''); } })
      .catch((err) => live && setError(err.message));
    return () => { live = false; };
  }, [debounced]);
  const [smart, setSmart] = useState<{ list_id: string; name: string; count: number }[]>([]);
  useEffect(() => {
    let live = true;
    rpc<{ audiences: { list_id: string | null; name: string; count: number }[] | null }>('marketing', 'smart_audiences_overview', {})
      .then((r) => { if (live) setSmart((r.audiences || []).filter((a): a is { list_id: string; name: string; count: number } => !!a.list_id)); })
      .catch(() => { /* Smart audiences not set up: the picker just stays hidden */ });
    return () => { live = false; };
  }, []);
  const toggle = (key: 'lifecycle' | 'tags', value: string) => {
    const list = new Set(audience[key] || []);
    if (list.has(value)) list.delete(value); else list.add(value);
    onChange({ ...audience, [key]: Array.from(list) });
  };
  return (
    <section className="card">
      <h3 className={m.title}>Who gets it</h3>
      <div className={m.fields}>
        <div className={m.chips} role="group" aria-label="People">
          {SOURCES.map((s) => <button key={s.key} type="button" disabled={disabled} aria-pressed={(audience.source || 'all') === s.key} onClick={() => onChange({ ...audience, source: s.key })}>{s.label}</button>)}
        </div>
        <div>
          <span className="small muted">Only these stages (none chosen means all)</span>
          <div className={m.chips} role="group" aria-label="Stages">
            {STAGES.map((s) => <button key={s.key} type="button" disabled={disabled} aria-pressed={(audience.lifecycle || []).includes(s.key)} onClick={() => toggle('lifecycle', s.key)}>{s.label}</button>)}
          </div>
        </div>
        {tags.length > 0 && (
          <div>
            <span className="small muted">With any of these tags</span>
            <div className={m.chips} role="group" aria-label="Tags">
              {tags.map((t) => <button key={t.id} type="button" disabled={disabled} aria-pressed={(audience.tags || []).includes(t.id)} onClick={() => toggle('tags', t.id)}>{t.name}</button>)}
            </div>
          </div>
        )}
        {smart.length > 0 && (
          <div>
            <span className="small muted">Only people in this smart audience</span>
            <div className={m.chips} role="group" aria-label="Smart audience">
              {smart.map((a) => <button key={a.list_id} type="button" disabled={disabled} aria-pressed={audience.list_id === a.list_id} onClick={() => onChange({ ...audience, list_id: audience.list_id === a.list_id ? undefined : a.list_id })}>{a.name} ({a.count})</button>)}
            </div>
          </div>
        )}
        {error && <ErrorNotice message={error} />}
        {reach ? (
          <>
            <div className={m.reach}><strong>{reach.reachable}</strong><span>{reach.reachable === 1 ? 'person' : 'people'} will get this{reach.suppressed ? `, ${reach.suppressed} skipped because they unsubscribed or bounced` : ''}</span></div>
            {reach.sample.length > 0 && <ul className={m.sample}>{reach.sample.map((p) => <li key={p.email}><span>{p.name || p.email}</span><span className="muted">{p.kind}</span></li>)}</ul>}
          </>
        ) : <Skeleton height={48} radius={8} />}
        <span className={m.hint}>Only people with an email address count. The unsubscribe list is checked again just before each email goes out.</span>
      </div>
    </section>
  );
}

function Preview({ form }: { form: Form }) {
  const input = useMemo(() => ({ subject: form.subject, preheader: form.preheader, blocks: form.blocks }), [form.subject, form.preheader, form.blocks]);
  const debounced = useDebounced(input, 400);
  const [email, setEmail] = useState<{ html: string; text: string } | null>(null);
  const [error, setError] = useState('');
  const [view, setView] = useState<'html' | 'text'>('html');
  useEffect(() => {
    let live = true;
    rpc<{ html: string; text: string }>('marketing', 'preview_email', { p_data: debounced })
      .then((r) => { if (live) { setEmail(r); setError(''); } })
      .catch((err) => live && setError(err.message));
    return () => { live = false; };
  }, [debounced]);
  return (
    <section className="card">
      <div className={m.row} style={{ justifyContent: 'space-between', marginBottom: 'var(--s-2)' }}>
        <h3 className={m.title} style={{ margin: 0 }}>Preview <span className="muted small">As Alex Morgan would see it</span></h3>
        <div className={m.model}>
          <button type="button" aria-pressed={view === 'html'} onClick={() => setView('html')}>Email</button>
          <button type="button" aria-pressed={view === 'text'} onClick={() => setView('text')}>Plain text</button>
        </div>
      </div>
      {error && <ErrorNotice message={error} />}
      <div className={m.previewHead}><strong>{form.subject || 'No subject yet'}</strong><span>{form.preheader || 'No preview line'}</span></div>
      {!email ? <Skeleton height={520} radius={0} /> : view === 'html'
        ? <iframe title="Email preview" className={m.frame} sandbox="" srcDoc={email.html} />
        : <pre className={m.textPreview}>{email.text}</pre>}
    </section>
  );
}

function Results({ detail }: { detail: Detail }) {
  const s = detail.stats;
  const [who, setWho] = useState<'all' | 'opened' | 'clicked' | 'problem'>('all');
  const [q, setQ] = useState('');
  const problem = (r: Detail['recent'][number]) => !!r.unsubscribed_at || ['failed', 'bounced', 'complained', 'skipped'].includes(r.status);
  const inView = (r: Detail['recent'][number], v: typeof who) => v === 'all' || (v === 'opened' ? !!r.opened_at : v === 'clicked' ? !!r.clicked_at : problem(r));
  const term = q.trim().toLowerCase();
  const matches = detail.recent.filter((r) => !term || `${r.name || ''} ${r.address}`.toLowerCase().includes(term));
  const people = matches.filter((r) => inView(r, who));
  const countOf = (v: typeof who) => matches.filter((r) => inView(r, v)).length;
  const openRate = pct(s.opened, s.delivered);
  const notes = [
    s.bounced && s.sent && s.bounced / s.sent > 0.02 ? `${s.bounced} emails bounced (${pctText(s.bounced, s.sent)}). Bounced addresses are never emailed again.` : '',
    s.failed ? `${s.failed} couldn’t be sent.` : '',
    s.delivered >= 50 && openRate < 15 ? `Only ${pctText(s.opened, s.delivered)} opened. A shorter, more specific subject usually helps next time.` : '',
    s.unsubscribed && s.delivered && s.unsubscribed / s.delivered > 0.01 ? `${pctText(s.unsubscribed, s.delivered)} unsubscribed, which is high. Check who this went to.` : ''
  ].filter(Boolean);
  const rows: [string, number, number][] = [
    ['Sent', s.sent, s.recipients], ['Delivered', s.delivered, s.sent], ['Opened', s.opened, s.delivered], ['Clicked', s.clicked, s.delivered]
  ];
  return (
    <>
      <div className="stats">
        <Stat label="People" value={(s.recipients || 0).toLocaleString()} note={<>{s.queued ? `${s.queued} still waiting` : s.skipped ? `${s.skipped} skipped, unsubscribed` : 'All sent'}</>} />
        <Stat label="Opened" value={pctText(s.opened, s.delivered)} note={<>{s.opened} of {s.delivered} delivered</>} />
        <Stat label="Clicked" value={pctText(s.clicked, s.delivered)} note={<>{s.clicked} people</>} />
        <Stat label="Unsubscribed" value={(s.unsubscribed || 0).toLocaleString()} note={<>{s.bounced} bounced{s.failed ? `, ${s.failed} not sent` : ''}</>} />
      </div>
      {notes.length > 0 && (
        <section className="card" aria-labelledby="cd-next">
          <h2 id="cd-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>{notes.map((n) => <li key={n}><span><span className="badge warn">Check</span> {n}</span></li>)}</ul>
        </section>
      )}
      <div className={m.grid}>
        <section className="card">
          <h2 className={m.title}>How it did</h2>
          <CompareBars rows={rows.map(([label, part, whole]) => ({ label: `${label} (${part.toLocaleString()})`, pct: pct(part, whole || 1), tone: label === 'Clicked' ? 'good' : 'accent' }))}
            note="Each bar is a share of the step before it." />
        </section>
        <section className="card">
          <h2 className={m.title}>Links clicked</h2>
          {detail.links.length === 0 ? <p className="muted" style={{ margin: 0 }}>This email has no links.</p> : (
            <div className="table-wrap"><table>
              <thead><tr><th scope="col">Link</th><th scope="col" className="num">People</th><th scope="col" className="num">Clicks</th></tr></thead>
              <tbody>{detail.links.map((l, i) => <tr key={i}><td className="wrap"><strong>{l.label}</strong><div className="muted small" style={{ overflowWrap: 'anywhere' }}>{l.url}</div></td><td className="num">{l.people}</td><td className="num">{l.clicks}</td></tr>)}</tbody>
            </table></div>
          )}
        </section>
      </div>
      <section className="card">
        <h2 className={m.title}>People <span className="muted small">Most recent activity first</span></h2>
        <div className={m.toolbar} style={{ marginBottom: 'var(--s-3)' }}>
          <input type="search" value={q} onChange={(e) => setQ(e.target.value)} placeholder="Search by name or email" aria-label="Search people in this campaign" />
          <Segmented label="Filter people" size="sm" value={who} onChange={setWho} options={[
            { value: 'all', label: `All ${countOf('all')}` }, { value: 'opened', label: `Opened ${countOf('opened')}` },
            { value: 'clicked', label: `Clicked ${countOf('clicked')}` }, { value: 'problem', label: `Problems ${countOf('problem')}` }]} />
        </div>
        <p className="sr-only" role="status" aria-live="polite">{people.length} shown</p>
        {people.length === 0 ? <EmptyState compact icon="inbox" title="Nobody matches" action={{ label: 'Clear filters', onClick: () => { setQ(''); setWho('all'); } }} /> : (
        <div className="table-wrap"><table>
          <caption className="sr-only">People who got this campaign</caption>
          <thead><tr><th scope="col">Person</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>Opened</th><th scope="col" className={m.hideSm}>Clicked</th></tr></thead>
          <tbody>{people.map((r) => {
            const sst = r.unsubscribed_at ? { label: 'Unsubscribed', badge: 'cancelled' } : SEND_STATUS[r.status] || SEND_STATUS.queued;
            return (
              <tr key={r.address}>
                <td><strong>{r.name || r.address}</strong><div className="muted small">{r.address}</div></td>
                <td><span className={`badge ${sst.badge}`}>{sst.label}</span>{r.last_error && r.status !== 'sent' && <div className="muted small">{r.last_error}</div>}</td>
                <td className={m.hideSm}>{r.opened_at ? dateTimeText(r.opened_at) : <span className="muted">-</span>}</td>
                <td className={m.hideSm}>{r.clicked_at ? dateTimeText(r.clicked_at) : <span className="muted">-</span>}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
        )}
      </section>
    </>
  );
}

const localInput = (date: Date) => new Date(date.getTime() - date.getTimezoneOffset() * 60000).toISOString().slice(0, 16);

function ScheduleModal({ detail, form, dirty, save, ab, onClose, onDone }: {
  detail: Detail; form: Form; dirty: boolean; save: (quiet?: boolean) => Promise<boolean>; ab?: boolean; onClose: () => void; onDone: () => void;
}) {
  const [when, setWhen] = useState<'now' | 'later'>(detail.campaign.scheduled_at ? 'later' : 'now');
  const [at, setAt] = useState(() => localInput(detail.campaign.scheduled_at ? new Date(detail.campaign.scheduled_at) : new Date(Date.now() + 3600 * 1000)));
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const first = useRef<HTMLInputElement>(null);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      if (dirty && !(await save(true))) return;
      try {
        const p_at = when === 'now' ? null : new Date(at).toISOString();
        const result = ab
          ? await rpc<{ scheduled_at: string; reach: number; test_size: number }>('marketing', 'ab_schedule', { p_campaign: detail.campaign.id, p_at })
          : await rpc<{ scheduled_at: string; reach: number; test_size?: number }>('marketing', 'schedule_campaign', { p_id: detail.campaign.id, p_at });
        toast.success(ab ? 'A/B test scheduled' : when === 'now' ? 'Sending now' : 'Scheduled', {
          detail: ab
            ? `${result.test_size} of ${result.reach} people get version A or B ${when === 'now' ? 'within a minute' : dateTimeText(result.scheduled_at)}. The winner goes to the rest.`
            : `${result.reach} ${result.reach === 1 ? 'person' : 'people'}, ${when === 'now' ? 'starting within a minute' : dateTimeText(result.scheduled_at)}.`
        });
        onClose();
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Send "${form.name}"`} onClose={onClose}>
      <form onSubmit={submit} className={m.fields}>
        <label className={m.check}><input ref={first} type="radio" name="when" checked={when === 'now'} onChange={() => setWhen('now')} /> Send now</label>
        <label className={m.check}><input type="radio" name="when" checked={when === 'later'} onChange={() => setWhen('later')} /> Send later</label>
        {when === 'later' && <label>Date and time<input type="datetime-local" value={at} min={localInput(new Date())} onChange={(e) => setAt(e.target.value)} required /></label>}
        <ul className={m.checklist}>
          <li className={form.subject ? m.done : m.todo}><strong>Subject line</strong><span className="muted small">{form.subject || 'Add one first'}</span></li>
          <li className={detail.address ? m.done : m.todo}><strong>Postal address in the footer</strong><span className="muted small">{detail.address || 'Add it in Marketing settings. The law requires it.'}</span></li>
          <li className={m.done}><strong>Unsubscribe link</strong><span className="muted small">Added to every email automatically, and the list is checked before each send.</span></li>
          <li className={detail.campaign.test_sent_at ? m.done : m.todo}><strong>Test sent</strong><span className="muted small">{detail.campaign.test_sent_at ? `Last test ${dateTimeText(detail.campaign.test_sent_at)}` : 'Worth sending yourself a test first'}</span></li>
        </ul>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{ab ? (when === 'now' ? 'Start the test now' : 'Schedule the test') : when === 'now' ? 'Send now' : 'Schedule'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

// Approval before send (8610): shows only when the company turned approval on.
function ApprovalAsk({ id, dirty }: { id: string; dirty: boolean }) {
  const [state, setState] = useState<{ enabled: boolean; status: string | null; note: string | null } | null>(null);
  const load = useCallback(async () => {
    try { setState(await rpc('marketing', 'approval_state', { p_kind: 'email', p_id: id })); } catch { setState(null); }
  }, [id]);
  useEffect(() => { load(); }, [load, dirty]);
  if (!state?.enabled) return null;
  if (state.status === 'approved') return <span className="badge paid">Approved</span>;
  if (state.status === 'pending') return <Link href="/dashboard/marketing/approvals" className="badge pending">Waiting for approval</Link>;
  const ask = async () => {
    if (dirty) { toast.error('Save your changes first'); return; }
    try { await rpc('marketing', 'approval_submit', { p_kind: 'email', p_id: id }); toast.success('Sent for approval'); await load(); }
    catch (err: any) { toast.error('Couldn’t send it for approval', { detail: err.message }); }
  };
  return <button onClick={ask} title={state.status === 'rejected' && state.note ? `Rejected: ${state.note}` : undefined}>{state.status === 'rejected' ? 'Ask for approval again' : 'Send for approval'}</button>;
}
