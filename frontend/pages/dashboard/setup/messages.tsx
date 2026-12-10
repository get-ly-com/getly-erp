// Setup > Messages: one place for the whole company to say "when this happens in any module, send a text,
// a WhatsApp message, an email or an in-app alert". Rules live in core (msg_overview / msg_rule_save) and
// queued messages are sent by the server every minute; pushMessages() just nudges it to go now.
import Link from 'next/link';
import { FormEvent, useCallback, useEffect, useMemo, useRef, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Stat from '@/components/ui/Stat';
import { rpc } from '@/lib/db';
import { CHANNEL_LABELS, OUTBOX_STATUS, delayLabel, pushMessages } from '@/lib/msgClient';
import useSubmit from '@/lib/useSubmit';
import c from '@/styles/core.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { FilterPills } from '@/components/AccountingKit';

export default function MessagesPage() {
  return <AppShell><Messages /></AppShell>;
}

type Channel = 'sms' | 'whatsapp' | 'email' | 'in_app';
type MsgEvent = { key: string; module: string; label: string; audience: 'customer' | 'staff'; placeholders: string[]; hint: string; sort: number };
type Rule = {
  id?: string; event_key: string; name: string; channels: string[]; delay_minutes: number; sms_body: string | null;
  email_subject: string | null; email_body: string | null; wa_template_id: string | null; wa_params: string[] | null;
  in_app_title: string | null; active: boolean; source?: string | null; sent_30d?: number; failed_30d?: number;
};
type Conn = { mode: 'test' | 'live'; ready: boolean; provider?: 'meta' | 'waboom' } | null;
type WaTemplate = { id: string; name: string; language: string; body: string; variables: number };
type Outbox = {
  id: string; event_key: string; channel: string; to_address: string | null; to_name: string | null; preview: string | null; status: string;
  error: string | null; simulated: boolean; next_attempt_at: string | null; sent_at: string | null; created_at: string;
};
type Overview = {
  can_edit: boolean; events: MsgEvent[]; rules: Rule[]; connections: { sms: Conn; whatsapp: Conn };
  wa_templates: WaTemplate[]; totals: { sent: number; queued: number; failed: number; skipped: number; sms: number; whatsapp: number; email: number };
  recent: Outbox[];
};

const CHANNELS: Channel[] = ['sms', 'whatsapp', 'email', 'in_app'];
const MODULE_LABELS: Record<string, string> = {
  pos: 'Point of sale', scheduler: 'Bookings', accounting: 'Invoices and payments', sales: 'Sales', shop: 'Online shop', crm: 'CRM',
  hr: 'People', staff: 'Staff', inventory: 'Stock', projects: 'Projects', support: 'Support', custom: 'Other', core: 'General'
};
const moduleLabel = (key: string) => MODULE_LABELS[key] || (key ? key.charAt(0).toUpperCase() + key.slice(1).replace(/[_-]/g, ' ') : 'Other');
const STATUS_BADGE: Record<string, string> = { sent: 'paid', delivered: 'paid', queued: 'pending', sending: 'pending', failed: 'overdue', skipped: 'void' };
const NO_MARGIN = { margin: 0 } as const;
const TIGHT = { gap: 4 } as const;
const SUB_LINE = { margin: '4px 0 0' } as const;
type RecentFilter = 'all' | 'sent' | 'waiting' | 'failed';
const RECENT_GROUP: Record<string, RecentFilter> = { sent: 'sent', delivered: 'sent', queued: 'waiting', sending: 'waiting', failed: 'failed', skipped: 'failed' };
const MAX_DELAY = 525600; // one year in minutes
const when = (value?: string | null) =>
  value ? new Date(value).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }) : '-';

// GSM-7 texts fit 160 characters (153 per part when split); anything else is unicode at 70 (67 per part)
const GSM = /^[A-Za-z0-9 \r\n@£$¥èéùìòÇØøÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ!"#¤%&'()*+,\-./:;<=>?¡ÄÖÑÜ§¿äöñüà^{}\\[~\]|€]*$/;
function smsCount(text: string) {
  if (!text) return { chars: 0, parts: 0, unicode: false };
  const unicode = !GSM.test(text);
  const chars = unicode ? text.length : text.length + (text.match(/[\^{}\\[~\]|€]/g) || []).length;
  const parts = unicode ? (chars <= 70 ? 1 : Math.ceil(chars / 67)) : (chars <= 160 ? 1 : Math.ceil(chars / 153));
  return { chars, parts, unicode };
}

const blankRule = (event: MsgEvent | undefined): Rule => ({
  event_key: event?.key || '', name: '', channels: [event?.audience === 'staff' && event.key !== 'staff.notification' ? 'in_app' : 'sms'],
  delay_minutes: 0, sms_body: '', email_subject: '', email_body: '', wa_template_id: null, wa_params: [], in_app_title: '', active: true
});

// Starter messages: fill in the editor with words that use whichever placeholders the event actually offers.
type Starter = { label: string; find: (e: MsgEvent) => boolean; build: (e: MsgEvent) => Partial<Rule> };
const pick = (e: MsgEvent, names: string[], before = '', after = '') => {
  const hit = names.find((n) => e.placeholders?.includes(n));
  return hit ? `${before}{${hit}}${after}` : '';
};
const STARTERS: Starter[] = [
  {
    label: 'Till receipt by text', find: (e) => e.key === 'pos.sale_completed',
    build: (e) => ({
      name: 'Till receipt', channels: ['sms'],
      sms_body: `Thanks for shopping with ${pick(e, ['company', 'company_name', 'business'], '', '') || 'us'}${pick(e, ['first_name', 'customer_name', 'name'], ', ')}. Total ${pick(e, ['total', 'amount'], '', '') || 'paid'}.${pick(e, ['receipt_url', 'link', 'url'], ' Your receipt: ')}`
    })
  },
  {
    label: 'Booking reminder', find: (e) => e.key === 'scheduler.booking_reminder',
    build: (e) => ({
      name: 'Booking reminder', channels: ['sms'],
      sms_body: `Hi${pick(e, ['first_name', 'customer_name', 'name'], ' ')}, a reminder of your booking${pick(e, ['service', 'service_name'], ' for ')}${pick(e, ['when', 'start_time', 'date', 'time'], ' on ')}.${pick(e, ['manage_url', 'link', 'url'], ' To change it: ')}`
    })
  },
  {
    label: 'Invoice overdue', find: (e) => /invoice/.test(e.key) && /overdue/.test(e.key),
    build: (e) => ({
      name: 'Invoice overdue', channels: ['email'],
      email_subject: `Invoice ${pick(e, ['invoice_number', 'number', 'reference'])} is overdue`.replace(/\s+/g, ' '),
      email_body: `Hi${pick(e, ['first_name', 'customer_name', 'name'], ' ')},\n\nInvoice ${pick(e, ['invoice_number', 'number', 'reference'])} for ${pick(e, ['amount_due', 'balance', 'total', 'amount']) || 'the amount due'} is now past its due date${pick(e, ['due_date'], ' (', ')')}.${pick(e, ['pay_url', 'link', 'url'], '\n\nYou can pay here: ')}\n\nThank you.`
    })
  },
  {
    label: 'Order shipped', find: (e) => /ship/.test(e.key),
    build: (e) => ({
      name: 'Order shipped', channels: ['sms'],
      sms_body: `Good news${pick(e, ['first_name', 'customer_name', 'name'], ' ')}: your order ${pick(e, ['order_number', 'number', 'reference'])} is on its way.${pick(e, ['tracking_url', 'tracking', 'link'], ' Track it: ')}`.replace(/\s+\./g, '.').replace(/ {2,}/g, ' ')
    })
  },
  {
    label: 'Staff alerts by text', find: (e) => e.key === 'staff.notification',
    build: (e) => ({ name: 'Staff alerts by text', channels: ['sms'], sms_body: `${pick(e, ['title', 'subject'], '', ': ')}${pick(e, ['body', 'message', 'text']) || 'You have a new alert in ErpJoy.'}` })
  }
];

function Messages() {
  const account = useAccount();
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Rule | null>(null);
  const [testing, setTesting] = useState<Rule | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('core', 'msg_overview')); setError(''); }
    catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { if (account) load(); }, [account?.tenantId, load]);

  const events = useMemo(() => (data?.events || []).filter((e) => e.key !== 'crm.sequence').sort((a, b) => a.sort - b.sort), [data]);
  const eventByKey = useMemo(() => new Map((data?.events || []).map((e) => [e.key, e])), [data]);
  const groups = useMemo(() => {
    const out: { module: string; events: MsgEvent[] }[] = [];
    events.forEach((e) => {
      const g = out.find((x) => x.module === e.module);
      if (g) g.events.push(e); else out.push({ module: e.module, events: [e] });
    });
    return out;
  }, [events]);
  const [find, setFind] = useState('');
  const [recentFilter, setRecentFilter] = useState<RecentFilter>('all');
  const shownGroups = useMemo(() => {
    const q = find.trim().toLowerCase();
    if (!q) return groups;
    return groups.map((g) => ({ ...g, events: moduleLabel(g.module).toLowerCase().includes(q) ? g.events
      : g.events.filter((e) => `${e.label} ${e.hint} ${(data?.rules || []).filter((r) => r.event_key === e.key).map((r) => r.name).join(' ')}`.toLowerCase().includes(q)) }))
      .filter((g) => g.events.length > 0);
  }, [groups, find, data]);
  const recentCounts = useMemo(() => {
    const out: Record<RecentFilter, number> = { all: 0, sent: 0, waiting: 0, failed: 0 };
    (data?.recent || []).forEach((m) => { out.all += 1; const k = RECENT_GROUP[m.status]; if (k) out[k] += 1; });
    return out;
  }, [data]);
  const shownRecent = useMemo(() => (data?.recent || []).filter((m) => recentFilter === 'all' || RECENT_GROUP[m.status] === recentFilter), [data, recentFilter]);

  const toggle = (rule: Rule) => run(async () => {
    try {
      setData(await rpc<Overview>('core', 'msg_rule_save', { p_data: { ...rule, active: !rule.active } }));
      toast.success(rule.active ? 'Turned off' : 'Turned on', { detail: rule.name });
      pushMessages();
    } catch (err: any) { toast.error('That didn’t change', { detail: err.message }); }
  });

  const remove = (rule: Rule) => run(async () => {
    if (!(await confirmDialog(`Delete the message "${rule.name}"? Messages already sent stay in the list below.`))) return;
    try {
      setData(await rpc<Overview>('core', 'msg_rule_delete', { p_id: rule.id }));
      toast.info('Message deleted');
    } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
  });

  const head = (
    <div className="page-head">
      <div>
        <h1>Messages</h1>
        <p className="muted">When something happens anywhere in ErpJoy, send a text, a WhatsApp message, an email or an in-app alert. Set it up once here for the whole company.</p>
      </div>
      <div className="actions"><Link href="/dashboard/setup" className="button ghost">Back to setup</Link></div>
    </div>
  );

  if (!data) {
    return (
      <div className="stack">
        {head}
        {error ? <ErrorNotice title="Messages didn’t load" message={error} onRetry={load} /> : <div role="status" aria-label="Loading"><SkeletonTable rows={8} columns={4} /></div>}
      </div>
    );
  }

  const canEdit = data.can_edit;
  const { sms, whatsapp } = data.connections || { sms: null, whatsapp: null };
  const anyTest = sms?.mode === 'test' || whatsapp?.mode === 'test';
  const t = data.totals || { sent: 0, queued: 0, failed: 0, skipped: 0, sms: 0, whatsapp: 0, email: 0 };
  const visibleRules = data.rules.filter((r) => r.event_key !== 'crm.sequence');
  const starters = STARTERS.map((s) => ({ s, e: events.find(s.find) })).filter((x) => x.e);
  const startFrom = (e: MsgEvent, patch: Partial<Rule> = {}) => setEditing({ ...blankRule(e), ...patch });

  const connLine = (conn: Conn) => {
    if (!conn) return <span className="badge void">Not connected</span>;
    return (
      <>
        <span className={`badge ${conn.ready ? 'paid' : 'pending'}`}>{conn.ready ? 'Ready' : 'Not ready yet'}</span>{' '}
        <span className={conn.mode === 'live' ? c.on : c.off}>{conn.mode === 'live' ? 'Live' : 'Test mode'}</span>
      </>
    );
  };

  return (
    <div className="stack">
      {head}

      <section className="card stack" aria-labelledby="msg-conn">
        <h3 id="msg-conn" style={NO_MARGIN}>How messages go out</h3>
        <div className={c.grid} style={{ gridTemplateColumns: 'repeat(auto-fill, minmax(220px, 1fr))' }}>
          <div className="stack" style={TIGHT}>
            <strong>SMS (Twilio)</strong>
            <div>{connLine(sms)}</div>
            <Link href="/dashboard/marketing/sms" className="small">{sms ? 'Twilio settings' : 'Connect Twilio'}</Link>
          </div>
          <div className="stack" style={TIGHT}>
            <strong>WhatsApp{whatsapp?.provider ? ` (${whatsapp.provider === 'waboom' ? 'Waboom' : 'Meta'})` : ''}</strong>
            <div>{connLine(whatsapp)}</div>
            <Link href="/dashboard/marketing/whatsapp/settings" className="small">{whatsapp ? 'WhatsApp settings' : 'Connect WhatsApp'}</Link>
          </div>
          <div className="stack" style={TIGHT}>
            <strong>Email</strong>
            <div className="muted small">Uses the company’s email sending.</div>
            <Link href="/dashboard/setup/email-sending" className="small">Email sending settings</Link>
          </div>
        </div>
        <p className="muted small" style={NO_MARGIN}>
          {anyTest ? 'Test mode simulates sends: messages show below marked “test” but nobody gets them. ' : ''}
          Texts and WhatsApp messages are paid to your own provider. Customers who opted out of texts are skipped.
        </p>
      </section>

      <div className="stats">
        <Stat label="Sent" value={t.sent.toLocaleString()} note="Last 30 days" tone={t.sent ? 'good' : undefined} />
        <Stat label="Waiting" value={t.queued.toLocaleString()} note="Queued or scheduled" />
        <Stat label="Didn’t send" value={t.failed.toLocaleString()} note="See the reason below" tone={t.failed ? 'bad' : undefined} />
        <Stat label="Not sent" value={t.skipped.toLocaleString()} note="No number, opted out or turned off" />
        <Stat label="By channel" value={`${t.sms.toLocaleString()} · ${t.whatsapp.toLocaleString()} · ${t.email.toLocaleString()}`} note="SMS · WhatsApp · email" />
      </div>

      {visibleRules.length === 0 && canEdit && starters.length > 0 && (
        <section className="card stack" aria-labelledby="msg-start">
          <div>
            <h3 id="msg-start" style={NO_MARGIN}>Starter messages</h3>
            <p className="muted small" style={SUB_LINE}>Pick one to open it ready to go. You can change the words before you save.</p>
          </div>
          <div className={c.actions}>
            {starters.map(({ s, e }) => (
              <button key={s.label} type="button" onClick={() => startFrom(e, s.build(e))}>{s.label}</button>
            ))}
          </div>
        </section>
      )}

      <label className="muted small">Find a message or event<input type="search" value={find} onChange={(e) => setFind(e.target.value)} placeholder="e.g. invoice, booking, order shipped" /></label>
      {shownGroups.length === 0 && (
        <div className="card"><EmptyState compact icon="search" title={find ? 'Nothing matches' : 'No events to message on yet'} line={find ? `No event or message matches “${find}”.` : 'Events appear here as modules are switched on.'} action={find ? { label: 'Clear search', onClick: () => setFind('') } : undefined} /></div>
      )}
      {shownGroups.map((g) => (
        <section className="card stack" key={g.module} aria-labelledby={`msg-${g.module}`}>
          <h3 id={`msg-${g.module}`} style={NO_MARGIN}>{moduleLabel(g.module)}</h3>
          {g.events.map((e) => {
            const rules = visibleRules.filter((r) => r.event_key === e.key);
            return (
              <div key={e.key} className="stack" style={{ gap: 6, paddingTop: 8, borderTop: '1px solid var(--border)' }}>
                <div className={c.head} style={{ marginBottom: 0 }}>
                  <div>
                    <strong>{e.label}</strong> <span className="chip">{e.audience === 'staff' ? 'To staff' : 'To customers'}</span>
                    {e.hint && <div className="muted small">{e.hint}</div>}
                  </div>
                  {canEdit && <button type="button" className="small" onClick={() => startFrom(e)} aria-label={`Add message for ${e.label}`}>Add message</button>}
                </div>
                {rules.length > 0 && (
                  <div className="table-wrap">
                    <table>
                      <caption className="sr-only">Messages for {e.label}</caption>
                      <thead><tr><th scope="col">Message</th><th scope="col">Sends by</th><th scope="col">When</th><th scope="col" className="num">Last 30 days</th><th scope="col">On</th>{canEdit && <th scope="col"><span className="sr-only">Actions</span></th>}</tr></thead>
                      <tbody>
                        {rules.map((r) => (
                          <tr key={r.id}>
                            <td className="wrap">
                              <strong>{r.name}</strong>
                              {r.source?.startsWith('industry:') && <> <span className="badge">From industry setup</span></>}
                            </td>
                            <td><span className={c.chips}>{r.channels.map((ch) => <span key={ch} className="chip">{CHANNEL_LABELS[ch] || ch}</span>)}</span></td>
                            <td className="small">{delayLabel(r.delay_minutes)}</td>
                            <td className="num">{(r.sent_30d || 0).toLocaleString()} sent{r.failed_30d ? <span className="error small"> · {r.failed_30d.toLocaleString()} didn’t send</span> : ''}</td>
                            <td>
                              <label className="check" style={{ marginTop: 0, whiteSpace: 'nowrap' }}>
                                <input type="checkbox" checked={r.active} disabled={!canEdit || busy} onChange={() => toggle(r)} aria-label={`${r.name} turned on`} />
                                {r.active ? 'On' : 'Off'}
                              </label>
                            </td>
                            {canEdit && (
                              <td className="row-actions">
                                <button className="small" onClick={() => setEditing({ ...r, wa_params: r.wa_params || [] })} aria-label={`Edit ${r.name}`}>Edit</button>{' '}
                                <button className="small" onClick={() => setTesting(r)} aria-label={`Test ${r.name}`}>Test</button>{' '}
                                <button className="small ghost" disabled={busy} onClick={() => remove(r)} aria-label={`Delete ${r.name}`}>Delete</button>
                              </td>
                            )}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </div>
            );
          })}
        </section>
      ))}

      <section className="card">
        <h3 style={{ marginTop: 0 }}>Recent messages</h3>
        {data.recent.length === 0 ? <EmptyState compact icon="chat" title="Nothing has been sent yet" line="Messages show here as soon as a rule above sends one." /> : (
          <div className="stack">
          <FilterPills<RecentFilter> label="Show recent messages" value={recentFilter} onChange={setRecentFilter} options={[
            { id: 'all', label: 'All', count: recentCounts.all }, { id: 'sent', label: 'Sent', count: recentCounts.sent },
            { id: 'waiting', label: 'Waiting', count: recentCounts.waiting }, { id: 'failed', label: 'Didn’t send', count: recentCounts.failed }
          ]} />
          {shownRecent.length === 0 ? <EmptyState compact tone={recentFilter === 'failed' ? 'done' : 'plain'} icon="inbox" title={recentFilter === 'failed' ? 'Every message went out' : 'None in this group'} action={{ label: 'Show all', onClick: () => setRecentFilter('all') }} /> : (
          <div className="table-wrap">
            <table>
              <caption className="sr-only">Recent messages</caption>
              <thead><tr><th scope="col">When</th><th scope="col">What happened</th><th scope="col">By</th><th scope="col">To</th><th scope="col">Message</th><th scope="col">Status</th></tr></thead>
              <tbody>
                {shownRecent.map((m) => {
                  const later = m.status === 'queued' && m.next_attempt_at && new Date(m.next_attempt_at).getTime() > Date.now();
                  return (
                    <tr key={m.id}>
                      <td className="small">{when(m.sent_at || m.created_at)}</td>
                      <td className="small">{eventByKey.get(m.event_key)?.label || m.event_key}</td>
                      <td>{CHANNEL_LABELS[m.channel] || m.channel}</td>
                      <td className="wrap small">{m.to_name && <div>{m.to_name}</div>}<span className="muted">{m.to_address || '-'}</span></td>
                      <td className="wrap small">{m.preview && m.preview.length > 90 ? `${m.preview.slice(0, 90)}…` : m.preview}</td>
                      <td>
                        <span className={`badge ${STATUS_BADGE[m.status] || ''}`}>{OUTBOX_STATUS[m.status] || m.status}</span>
                        {m.simulated && <> <span className="chip">test</span></>}
                        {later && <div className="muted small">Scheduled for {when(m.next_attempt_at)}</div>}
                        {m.error && <div className="muted small">{m.error}</div>}
                      </td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
          )}
          </div>
        )}
      </section>

      {editing && <RuleEditor rule={editing} events={events} templates={data.wa_templates || []} onClose={() => setEditing(null)} onSaved={(d) => { setData(d); setEditing(null); }} />}
      {testing && <TestForm rule={testing} onClose={() => setTesting(null)} onDone={(d) => { setData(d); setTesting(null); }} />}
    </div>
  );
}

type FieldKey = 'sms_body' | 'email_subject' | 'email_body' | 'in_app_title' | `wa_${number}`;

function RuleEditor({ rule, events, templates, onClose, onSaved }: {
  rule: Rule; events: MsgEvent[]; templates: WaTemplate[]; onClose: () => void; onSaved: (d: Overview) => void;
}) {
  const startUnit = rule.delay_minutes && rule.delay_minutes % 1440 === 0 ? 'days' : rule.delay_minutes && rule.delay_minutes % 60 === 0 ? 'hours' : 'minutes';
  const per = { minutes: 1, hours: 60, days: 1440 } as const;
  const [form, setForm] = useState<Rule>({ ...rule, wa_params: rule.wa_params || [] });
  const [unit, setUnit] = useState<keyof typeof per>(startUnit);
  const [amount, setAmount] = useState(String(rule.delay_minutes ? rule.delay_minutes / per[startUnit] : 0));
  const [error, setError] = useState('');
  const [focused, setFocused] = useState<FieldKey>('sms_body');
  const fields = useRef<Record<string, HTMLInputElement | HTMLTextAreaElement | null>>({});
  const { busy, run } = useSubmit();

  const event = events.find((e) => e.key === form.event_key);
  const staff = event?.audience === 'staff';
  const noInApp = !staff || form.event_key === 'staff.notification';
  const has = (ch: Channel) => form.channels.includes(ch);
  const template = templates.find((x) => x.id === form.wa_template_id);
  const sms = smsCount(form.sms_body || '');
  const minutes = Math.round(Number(amount || 0) * per[unit]);

  const set = (patch: Partial<Rule>) => setForm((f) => ({ ...f, ...patch }));
  const setChannel = (ch: Channel, on: boolean) => set({ channels: on ? [...form.channels.filter((x) => x !== ch), ch] : form.channels.filter((x) => x !== ch) });
  const changeEvent = (key: string) => {
    const e = events.find((x) => x.key === key);
    const blockApp = e?.audience !== 'staff' || key === 'staff.notification';
    set({ event_key: key, channels: blockApp ? form.channels.filter((x) => x !== 'in_app') : form.channels });
  };
  const pickTemplate = (id: string) => {
    const tpl = templates.find((x) => x.id === id);
    const n = tpl?.variables || 0;
    set({ wa_template_id: id || null, wa_params: Array.from({ length: n }, (_, i) => form.wa_params?.[i] || '') });
  };
  const setParam = (i: number, value: string) => set({ wa_params: (form.wa_params || []).map((p, j) => (j === i ? value : p)) });

  const valueOf = (key: FieldKey) => (key.startsWith('wa_') ? form.wa_params?.[Number(key.slice(3))] || '' : (form[key as keyof Rule] as string) || '');
  const writeTo = (key: FieldKey, value: string) => (key.startsWith('wa_') ? setParam(Number(key.slice(3)), value) : set({ [key]: value } as Partial<Rule>));
  const insert = (name: string) => {
    const el = fields.current[focused];
    const token = `{${name}}`;
    const current = valueOf(focused);
    const start = el?.selectionStart ?? current.length;
    const end = el?.selectionEnd ?? current.length;
    writeTo(focused, current.slice(0, start) + token + current.slice(end));
    requestAnimationFrame(() => { if (el) { el.focus(); el.setSelectionRange(start + token.length, start + token.length); } });
  };
  const bind = (key: FieldKey) => ({
    ref: (el: HTMLInputElement | HTMLTextAreaElement | null) => { fields.current[key] = el; },
    onFocus: () => setFocused(key)
  });

  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!form.channels.length) { setError('Pick at least one way to send it.'); return; }
    if (!Number.isFinite(minutes) || minutes < 0 || minutes > MAX_DELAY) { setError('The wait can be from right away up to one year.'); return; }
    run(async () => {
      try {
        const saved = await rpc<Overview>('core', 'msg_rule_save', {
          p_data: {
            id: form.id || null, event_key: form.event_key, name: form.name, channels: form.channels, delay_minutes: minutes,
            sms_body: form.sms_body || null,
            email_subject: form.email_subject || null, email_body: form.email_body || null,
            wa_template_id: form.wa_template_id || null, wa_params: form.wa_params || [],
            in_app_title: form.in_app_title || null, active: form.active
          }
        });
        toast.success(form.id ? 'Message saved' : 'Message added', { detail: form.active ? 'It sends the next time this happens.' : 'It is turned off for now.' });
        pushMessages();
        onSaved(saved);
      } catch (err: any) { setError(err.message); }
    });
  };

  const placeholderChips = event?.placeholders?.length ? (
    <div>
      <span className="muted small">Click to add to the box you are typing in: </span>
      <span className={c.chips} style={{ display: 'inline-flex' }}>
        {event.placeholders.map((p) => (
          <button key={p} type="button" className="chip" style={{ border: 0, cursor: 'pointer' }} onMouseDown={(ev) => ev.preventDefault()} onClick={() => insert(p)}>{`{${p}}`}</button>
        ))}
      </span>
    </div>
  ) : null;

  return (
    <Modal title={form.id ? `Edit ${rule.name}` : 'New message'} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <div className="form-grid">
          <label>When this happens
            <select required value={form.event_key} onChange={(e) => changeEvent(e.target.value)}>
              <option value="" disabled>Pick what happens</option>
              {events.map((e) => <option key={e.key} value={e.key}>{moduleLabel(e.module)}: {e.label}</option>)}
            </select>
          </label>
          <label>Name<input required maxLength={120} value={form.name} onChange={(e) => set({ name: e.target.value })} placeholder="Only your team sees this" /></label>
        </div>
        {event && (
          <p className="muted small" style={NO_MARGIN}>
            {event.hint ? `${event.hint} ` : ''}
            {staff ? 'Staff messages go to the person concerned, such as the person assigned, or to owners and admins when there is nobody else.' : 'Goes to the customer, using the number or email on their record.'}
          </p>
        )}

        <fieldset style={{ border: 0, padding: 0, margin: 0 }}>
          <legend className="small" style={{ fontWeight: 600 }}>Send by</legend>
          <div className={c.actions}>
            {CHANNELS.map((ch) => {
              const off = ch === 'in_app' && noInApp;
              return (
                <label key={ch} className="check" style={{ marginTop: 4 }} title={off ? 'In-app alerts are only for staff' : undefined}>
                  <input type="checkbox" checked={has(ch) && !off} disabled={off} onChange={(e) => setChannel(ch, e.target.checked)} />
                  {CHANNEL_LABELS[ch]}
                </label>
              );
            })}
          </div>
        </fieldset>

        <div className="form-grid">
          <label>Wait before sending
            <input type="number" inputMode="numeric" min="0" step="1" value={amount} onChange={(e) => setAmount(e.target.value)} />
          </label>
          <label>&nbsp;
            <select value={unit} onChange={(e) => setUnit(e.target.value as keyof typeof per)} aria-label="Wait unit">
              <option value="minutes">Minutes</option>
              <option value="hours">Hours</option>
              <option value="days">Days</option>
            </select>
          </label>
        </div>
        <p className="muted small" style={NO_MARGIN}>{minutes > 0 ? delayLabel(minutes) : 'Sends right away'}. Up to one year.</p>

        {placeholderChips}

        {has('sms') && (
          <label>Text message
            <textarea rows={4} maxLength={1600} value={form.sms_body || ''} onChange={(e) => set({ sms_body: e.target.value })} {...bind('sms_body')}
              placeholder="Hi {first_name}, thanks for your visit today." />
            <span className="muted small">
              {sms.chars} characters, {sms.parts} {sms.parts === 1 ? 'text' : 'texts'}{sms.unicode ? ' (special characters or emoji: 70 per text)' : ' (160 per text)'}.
              {!staff && ' Customers can reply STOP to opt out.'}
            </span>
          </label>
        )}

        {has('email') && (
          <>
            <label>Email subject<input maxLength={200} value={form.email_subject || ''} onChange={(e) => set({ email_subject: e.target.value })} {...bind('email_subject')} /></label>
            <label>Email message<textarea rows={6} value={form.email_body || ''} onChange={(e) => set({ email_body: e.target.value })} {...bind('email_body')} /></label>
          </>
        )}

        {has('whatsapp') && (
          templates.length === 0 ? (
            <div className="card" role="note">
              <strong>No approved WhatsApp templates yet</strong>
              <p className="muted small" style={SUB_LINE}>
                WhatsApp only lets businesses start a chat with an approved template. <Link href="/dashboard/marketing/whatsapp/templates">Add a template</Link>, then come back and pick it here.
              </p>
            </div>
          ) : (
            <>
              <label>WhatsApp template
                <select value={form.wa_template_id || ''} onChange={(e) => pickTemplate(e.target.value)}>
                  <option value="">Pick a template</option>
                  {templates.map((x) => <option key={x.id} value={x.id}>{x.name} ({x.language})</option>)}
                </select>
              </label>
              {template && (
                <>
                  <div className="card small" style={{ whiteSpace: 'pre-wrap' }}><span className="muted">Template</span><br />{template.body}</div>
                  {Array.from({ length: template.variables }, (_, i) => (
                    <label key={i}>{`Fills {{${i + 1}}}`}
                      <input value={form.wa_params?.[i] || ''} onChange={(e) => setParam(i, e.target.value)} {...bind(`wa_${i}`)} placeholder="Type text or click a placeholder above" />
                    </label>
                  ))}
                </>
              )}
            </>
          )
        )}

        {has('in_app') && staff && (
          <label>In-app alert title<input maxLength={200} value={form.in_app_title || ''} onChange={(e) => set({ in_app_title: e.target.value })} {...bind('in_app_title')} /></label>
        )}

        <label className="check"><input type="checkbox" checked={form.active} onChange={(e) => set({ active: e.target.checked })} />Turned on</label>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{busy ? 'Saving…' : form.id ? 'Save' : 'Add message'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}

function TestForm({ rule, onClose, onDone }: { rule: Rule; onClose: () => void; onDone: (d: Overview) => void }) {
  const [phone, setPhone] = useState('');
  const [email, setEmail] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const wantsPhone = rule.channels.includes('sms') || rule.channels.includes('whatsapp');
  const wantsEmail = rule.channels.includes('email');
  const submit = (e: FormEvent) => {
    e.preventDefault();
    if (!phone.trim() && !email.trim()) { setError('Type a mobile number or an email address.'); return; }
    run(async () => {
      try {
        const d = await rpc<Overview>('core', 'msg_rule_test', { p_id: rule.id, p_phone: phone.trim() || null, p_email: email.trim() || null });
        toast.success('Test queued', { detail: 'Check the recent messages list in a moment.' });
        pushMessages().then(() => rpc<Overview>('core', 'msg_overview').then(onDone).catch(() => onDone(d)));
        onDone(d);
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Test ${rule.name}`} onClose={onClose}>
      <form onSubmit={submit} className="stack">
        <p className="muted small" style={NO_MARGIN}>Sends this message now with sample details. In test mode it is simulated and nobody gets it.</p>
        {wantsPhone && <label>Mobile number<input type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} placeholder="+1 415 555 0100" /></label>}
        {wantsEmail && <label>Email<input type="email" value={email} onChange={(e) => setEmail(e.target.value)} placeholder="you@example.com" /></label>}
        {!wantsPhone && !wantsEmail && (
          <>
            <label>Mobile number<input type="tel" value={phone} onChange={(e) => setPhone(e.target.value)} /></label>
            <label>Email<input type="email" value={email} onChange={(e) => setEmail(e.target.value)} /></label>
          </>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button className="primary" disabled={busy}>{busy ? 'Sending…' : 'Send test'}</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
