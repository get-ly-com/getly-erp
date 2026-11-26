import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Person, PersonSelect, Pill, Stat, confirmDelete, day, hasText, money, openRow, todayIso, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';

export default function Disputes() {
  return <AppShell><DisputesApp /></AppShell>;
}

type Status = 'open' | 'investigating' | 'resolved_credit' | 'resolved_reissue' | 'rejected' | 'withdrawn';
type Line = { index: number; description: string; quantity: number; amount: number; unit_price?: number };
type Dispute = {
  id: string; reference: string; invoice_id: string; invoice_number: string; invoice_status: string; invoice_due: string;
  balance: number; invoice_total: number; currency: string; customer_id: string | null; customer: string;
  scope: 'invoice' | 'lines'; lines: Line[]; amount: number; reason: string; reason_label: string;
  contact_name: string | null; contact_email: string | null; contact_phone: string | null; note: string | null;
  owner_id: string | null; owner: string | null; raised_on: string; due_on: string | null; status: Status; status_label: string;
  live: boolean; overdue: boolean; days_open: number; resolution_note: string | null; resolved_amount: number | null;
  resolved_at: string | null; resolved_by: string | null; credit_note_id: string | null; credit_number: string | null; credit_voided: boolean;
  reissue_invoice_id: string | null; reissue_number: string | null; created_by: string | null; created_at: string;
};
type Detail = Dispute & {
  invoice_lines: Line[];
  events: { id: string; kind: string; body: string | null; from_status: string | null; to_status: string | null; to_label: string | null; by: string | null; at: string }[];
};
type PickInvoice = { id: string; number: string; customer: string; balance: number; currency: string; due: string };
type Data = {
  currency: string; can_manage: boolean; disputes: Dispute[]; invoices: PickInvoice[]; people: Person[];
  stats: { open: number; investigating: number; overdue: number; on_hold: number; disputed: number; resolved_12m: number; avg_days: number | null; credited_12m: number };
  reasons: { reason: string; label: string; count: number; open: number }[];
};

const REASONS: Record<string, string> = {
  pricing: 'Pricing', quantity: 'Quantity', damaged: 'Damaged', not_received: 'Not received', duplicate: 'Duplicate', quality: 'Quality', other: 'Other'
};
const TONE: Record<Status, 'good' | 'warn' | 'bad' | 'info' | 'muted'> = {
  open: 'warn', investigating: 'info', resolved_credit: 'good', resolved_reissue: 'good', rejected: 'muted', withdrawn: 'muted'
};
type View = 'live' | 'overdue' | 'closed' | 'all';
const TITLE = 'Invoice disputes';
const LINE = 'When a customer queries an invoice, log it here. Reminders stop for that invoice until the dispute is settled, by a credit note, a new invoice, or the customer agreeing to pay.';

function DisputesApp() {
  const router = useRouter();
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Dispute | 'new' | null>(null);
  const [startInvoice, setStartInvoice] = useState('');
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('live');
  const [version, setVersion] = useState(0);

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('accounting', 'dispute_overview'));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const reload = () => { load(); setVersion((v) => v + 1); };

  // ?id= opens a dispute, ?invoice= starts a new one on that invoice
  useEffect(() => {
    if (typeof router.query.id === 'string') setOpenId(router.query.id);
    if (typeof router.query.invoice === 'string' && canEdit) { setStartInvoice(router.query.invoice); setEditing('new'); }
  }, [router.query.id, router.query.invoice, canEdit]);

  const head = (
    <PageHead title={TITLE} line={LINE}>
      {canEdit && data && <button className="primary" onClick={() => { setStartInvoice(''); setEditing('new'); }}>Raise a dispute</button>}
    </PageHead>
  );

  if (error && !data) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Disputes didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<div role="status" aria-label="Loading disputes" className="stack"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div></div>;

  const s = data.stats;
  const top = data.reasons[0];
  const matching = data.disputes.filter((d) => hasText(q, d.reference, d.invoice_number, d.customer, d.reason_label, d.owner, d.contact_name));
  const inView = (d: Dispute, v: View) => v === 'all' || (v === 'live' ? d.live : v === 'overdue' ? d.overdue : !d.live);
  const shown = matching.filter((d) => inView(d, view));
  const count = (v: View) => matching.filter((d) => inView(d, v)).length;
  const open = data.disputes.find((d) => d.id === openId) || null;
  const close = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/accounting/disputes', undefined, { shallow: true }); };

  return (
    <div className="stack">
      <AccountingNav />
      {head}

      <div className="stats">
        <Stat label="Open disputes" value={s.open} tone={s.overdue ? 'warn' : undefined}
          note={s.open ? `${s.investigating} being investigated${s.overdue ? `, ${s.overdue} past their due date` : ''}` : 'Nothing in dispute'} />
        <Stat label="Amount on hold" value={money(s.on_hold, data.currency)}
          note={s.open ? `Reminders paused on these invoices. ${money(s.disputed, data.currency)} of it is in dispute.` : 'No reminders paused'} />
        <Stat label="Average days to resolve" value={s.avg_days === null ? '-' : Number(s.avg_days).toFixed(1)}
          note={s.resolved_12m ? `${s.resolved_12m} settled in the last 12 months, ${money(s.credited_12m, data.currency)} credited` : 'Shows once disputes are settled'} />
        <Stat label="Top reason" value={top ? top.label : '-'}
          note={top ? data.reasons.slice(0, 3).map((r) => `${r.label} ${r.count}`).join(', ') : 'Last 12 months'} />
      </div>

      <div className="card table-wrap">
        {data.disputes.length === 0 ? (
          <EmptyState icon="inbox" title="No disputes" line="When a customer says an invoice is wrong, raise a dispute on it. Reminders stop until you settle it."
            action={canEdit ? { label: 'Raise a dispute', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search disputes" value={view} onChange={setView} shown={shown.length} noun="disputes"
              options={[{ value: 'live', label: `Open (${count('live')})` }, { value: 'overdue', label: `Past due (${count('overdue')})` },
                { value: 'closed', label: `Settled (${count('closed')})` }, { value: 'all', label: `All (${count('all')})` }]} />
            {shown.length === 0 ? (
              <EmptyState compact icon="inbox" title="No disputes match" line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} />
            ) : (
              <table>
                <thead><tr><th>Dispute</th><th>Invoice</th><th className="num">Amount</th><th>Owner</th><th>Due</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((d) => (
                    <tr key={d.id} {...openRow(() => setOpenId(d.id))}>
                      <td className="wrap"><strong>{d.reference}</strong><div className="muted small">{d.reason_label}{d.scope === 'lines' ? `, ${d.lines.length} ${d.lines.length === 1 ? 'line' : 'lines'}` : ''}</div></td>
                      <td className="wrap">{d.invoice_number}<div className="muted small">{d.customer}</div></td>
                      <td className="num">{money(d.amount, d.currency)}</td>
                      <td>{d.owner || <span className="muted">No one</span>}</td>
                      <td>{d.live ? (d.due_on ? <span className={d.overdue ? g.bad : ''}>{day(d.due_on)}</span> : '-') : <span className="muted small">{d.days_open} {d.days_open === 1 ? 'day' : 'days'}</span>}</td>
                      <td><Pill tone={TONE[d.status]}>{d.status_label}</Pill></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open ? `${open.reference} on ${open.invoice_number}` : ''} subtitle={open ? `${open.customer} · ${open.reason_label}` : ''} width={620}
        onClose={close} footer={open && canEdit && open.live ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <DisputeDetail key={`${open.id}-${version}`} dispute={open} invoices={data.invoices} canEdit={canEdit}
          canManage={data.can_manage} onChanged={reload} onDeleted={() => { close(); load(); }} />}
      </Drawer>

      {editing && (
        <DisputeForm dispute={editing === 'new' ? null : editing} invoices={data.invoices} people={data.people} startInvoice={startInvoice}
          onClose={() => { setEditing(null); if (router.query.invoice) router.replace('/dashboard/accounting/disputes', undefined, { shallow: true }); }}
          onSaved={(id) => { setEditing(null); reload(); setOpenId(id); if (router.query.invoice) router.replace('/dashboard/accounting/disputes', undefined, { shallow: true }); }} />
      )}
    </div>
  );
}

function DisputeDetail({ dispute, invoices, canEdit, canManage, onChanged, onDeleted }: {
  dispute: Dispute; invoices: PickInvoice[]; canEdit: boolean; canManage: boolean; onChanged: () => void; onDeleted: () => void;
}) {
  const [data, setData] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [note, setNote] = useState('');
  const [action, setAction] = useState<'credit' | 'resolved_reissue' | 'rejected' | 'withdrawn' | 'open' | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Detail>('accounting', 'dispute_detail', { p_id: dispute.id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [dispute.id]);
  useEffect(() => { load(); }, [load]);

  const addNote = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'dispute_add_note', { p_id: dispute.id, p_note: note });
        setNote('');
        toast.success('Note added');
        load();
      } catch (err: any) { toast.error('Couldn’t add the note', { detail: err.message }); }
    });
  };
  const investigate = () => run(async () => {
    try {
      await rpc('accounting', 'dispute_set_status', { p_id: dispute.id, p_data: { status: 'investigating' } });
      toast.success('Marked as investigating');
      onChanged();
    } catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });
  const remove = () => {
    if (!confirmDelete(`${dispute.reference} and its timeline`)) return;
    run(async () => {
      try { await rpc('accounting', 'dispute_delete', { p_id: dispute.id }); toast.success('Dispute deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!data) return <div role="status" aria-label="Loading"><SkeletonText lines={6} /></div>;
  const d = data;

  return (
    <div className="stack">
      {d.live
        ? <p className="notice">Reminders for {d.invoice_number} are paused while this is open.</p>
        : d.status === 'resolved_credit' && d.credit_voided ? <p className="notice">Credit note {d.credit_number} was voided on the invoice, so the full balance is owed again.</p> : null}

      <div className={g.section}>
        <dl className={g.kv}>
          {([
            ['Status', <Pill key="s" tone={TONE[d.status]}>{d.status_label}</Pill>],
            ['Invoice', <span key="i"><Link href={`/dashboard/accounting/invoice/${d.invoice_id}`}>{d.invoice_number}</Link>, {money(d.balance, d.currency)} owed of {money(d.invoice_total, d.currency)}</span>],
            ['In dispute', `${money(d.amount, d.currency)} ${d.scope === 'invoice' ? 'on the whole invoice' : `on ${d.lines.length} ${d.lines.length === 1 ? 'line' : 'lines'}`}`],
            ['Reason', d.reason_label],
            ['Owner', d.owner || 'No one'],
            ['Raised', `${day(d.raised_on)}${d.created_by ? ` by ${d.created_by}` : ''}`],
            ['Settle by', <span key="d" className={d.overdue ? g.bad : ''}>{d.due_on ? day(d.due_on) : '-'}</span>],
            (d.contact_name || d.contact_email || d.contact_phone) ? ['Customer contact', [d.contact_name, d.contact_email, d.contact_phone].filter(Boolean).join(', ')] : null,
            d.credit_number ? ['Credit note', `${d.credit_number} for ${money(d.resolved_amount, d.currency)}${d.credit_voided ? ' (voided)' : ''}`] : null,
            d.status === 'resolved_reissue' ? ['Replacement', d.reissue_invoice_id ? <Link key="r" href={`/dashboard/accounting/invoice/${d.reissue_invoice_id}`}>{d.reissue_number}</Link> : 'Not linked'] : null,
            d.resolution_note ? ['How it was settled', d.resolution_note] : null
          ] as ([string, ReactNode] | null)[]).filter((row): row is [string, ReactNode] => !!row).map(([label, value]) => (
            <div key={label}><dt>{label}</dt><dd>{value}</dd></div>
          ))}
        </dl>
        {d.note && <p className="wrap">{d.note}</p>}
      </div>

      {d.scope === 'lines' && (
        <div className={g.section}>
          <h4>Disputed lines</h4>
          <ul className={g.list}>
            {d.lines.map((l) => <li key={l.index}><span className={g.grow}>{l.description || `Line ${l.index + 1}`}<span className="muted small">Quantity {l.quantity}</span></span><span>{money(l.amount, d.currency)}</span></li>)}
          </ul>
        </div>
      )}

      {canEdit && (
        <div className="row-actions">
          {d.live && <button className="primary" disabled={busy || !['sent', 'partial'].includes(d.invoice_status)} onClick={() => setAction('credit')}>Issue credit note</button>}
          {d.status === 'open' && <button disabled={busy} onClick={investigate}>Mark investigating</button>}
          {d.live && <button disabled={busy} onClick={() => setAction('resolved_reissue')}>Resolved by reissue</button>}
          {d.live && <button disabled={busy} onClick={() => setAction('rejected')}>Reject, customer pays</button>}
          {d.live && <button disabled={busy} onClick={() => setAction('withdrawn')}>Withdrawn</button>}
          {!d.live && d.status !== 'resolved_credit' && <button disabled={busy} onClick={() => setAction('open')}>Reopen</button>}
          {canManage && !d.credit_note_id && <button className="danger" disabled={busy} onClick={remove}>Delete</button>}
        </div>
      )}

      <div className={g.section}>
        <h4>Timeline</h4>
        {canEdit && (
          <form onSubmit={addNote} className={g.fields}>
            <label>Add a note<textarea required maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Called the customer, asked for photos of the damage" /></label>
            <div><button className="small" disabled={busy || !note.trim()}>Add note</button></div>
          </form>
        )}
        <ul className={g.list}>
          {d.events.map((e) => (
            <li key={e.id}>
              <span className={g.grow}>
                <strong>{e.kind === 'raised' ? 'Raised' : e.kind === 'note' ? 'Note' : e.kind === 'edit' ? 'Edited' : e.kind === 'credit' ? 'Credit note issued' : e.to_label}</strong>
                {e.body && <span className="wrap">{e.body}</span>}
                <span className="muted small">{e.by || 'Someone'}, {when(e.at)}</span>
              </span>
            </li>
          ))}
        </ul>
      </div>

      {action === 'credit' && <CreditForm dispute={d} onClose={() => setAction(null)} onDone={() => { setAction(null); onChanged(); }} />}
      {action && action !== 'credit' && <StatusForm dispute={d} status={action} invoices={invoices} onClose={() => setAction(null)} onDone={() => { setAction(null); onChanged(); }} />}
    </div>
  );
}

function CreditForm({ dispute, onClose, onDone }: { dispute: Detail; onClose: () => void; onDone: () => void }) {
  const [amount, setAmount] = useState(String(Math.min(Number(dispute.amount), Number(dispute.balance))));
  const [date, setDate] = useState(todayIso());
  const [note, setNote] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const res = await rpc<{ credit_number: string }>('accounting', 'dispute_resolve_credit', { p_id: dispute.id, p_data: { amount, date, note } });
        toast.success(`Credit note ${res.credit_number} issued`, { detail: `${dispute.reference} is resolved. Reminders resume for any balance left on ${dispute.invoice_number}.` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Credit note for ${dispute.reference}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">This raises a credit note on {dispute.invoice_number} for the agreed amount, posts it to the ledger like any other credit note, and closes the dispute. {money(dispute.balance, dispute.currency)} is still owed.</p>
        <div className="form-grid">
          <label>Agreed amount ({dispute.currency})<input required type="number" min="0.01" step="0.01" max={dispute.balance} value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          <label>Credit note date<input required type="date" value={date} onChange={(e) => setDate(e.target.value)} /></label>
        </div>
        <label>Note<textarea maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Agreed to credit the three broken bottles" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Issue credit note</button></div>
      </form>
    </Modal>
  );
}

function StatusForm({ dispute, status, invoices, onClose, onDone }: {
  dispute: Detail; status: 'resolved_reissue' | 'rejected' | 'withdrawn' | 'open'; invoices: PickInvoice[]; onClose: () => void; onDone: () => void;
}) {
  const [note, setNote] = useState('');
  const [reissue, setReissue] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const copy = {
    resolved_reissue: { title: 'Resolved by reissue', line: 'A corrected invoice replaces this one. Void the original from the invoice page if it should no longer be owed.', button: 'Mark resolved', placeholder: 'Reissued at the quoted price' },
    rejected: { title: 'Reject the dispute', line: 'The invoice stands and the customer pays it. Reminders resume.', button: 'Reject', placeholder: 'The price matches the signed quote' },
    withdrawn: { title: 'Dispute withdrawn', line: 'The customer has dropped the query. Reminders resume.', button: 'Mark withdrawn', placeholder: 'Customer found the delivery' },
    open: { title: 'Reopen the dispute', line: 'Reminders for the invoice pause again.', button: 'Reopen', placeholder: 'Customer came back with new photos' }
  }[status];
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'dispute_set_status', { p_id: dispute.id, p_data: { status, note, reissue_invoice_id: reissue || null } });
        toast.success(status === 'open' ? 'Reopened' : 'Dispute closed', { detail: status === 'open' ? `Reminders for ${dispute.invoice_number} are paused.` : `Reminders resume for any balance left on ${dispute.invoice_number}.` });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={copy.title} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">{copy.line}</p>
        {status === 'resolved_reissue' && (
          <label>Replacement invoice (optional)
            <select value={reissue} onChange={(e) => setReissue(e.target.value)}>
              <option value="">Not linked</option>
              {invoices.filter((i) => i.id !== dispute.invoice_id).map((i) => <option key={i.id} value={i.id}>{i.number}, {i.customer}, {money(i.balance, i.currency)}</option>)}
            </select>
          </label>
        )}
        <label>Note{status === 'open' ? ' (optional)' : ''}<textarea required={status !== 'open'} maxLength={4000} value={note} onChange={(e) => setNote(e.target.value)} placeholder={copy.placeholder} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{copy.button}</button></div>
      </form>
    </Modal>
  );
}

function DisputeForm({ dispute, invoices, people, startInvoice, onClose, onSaved }: {
  dispute: Dispute | null; invoices: PickInvoice[]; people: Person[]; startInvoice: string; onClose: () => void; onSaved: (id: string) => void;
}) {
  const me = people.find((p) => p.is_me);
  const plus14 = () => { const t = new Date(`${todayIso()}T00:00:00`); t.setDate(t.getDate() + 14); return `${t.getFullYear()}-${String(t.getMonth() + 1).padStart(2, '0')}-${String(t.getDate()).padStart(2, '0')}`; };
  const [form, setForm] = useState({
    invoice_id: dispute?.invoice_id || startInvoice || '',
    scope: dispute?.scope || 'invoice' as 'invoice' | 'lines',
    lines: (dispute?.lines || []).map((l) => l.index),
    amount: dispute ? String(dispute.amount) : '',
    reason: dispute?.reason || '',
    contact_name: dispute?.contact_name || '',
    contact_email: dispute?.contact_email || '',
    contact_phone: dispute?.contact_phone || '',
    note: dispute?.note || '',
    owner_id: dispute ? dispute.owner_id || '' : me?.id || '',
    raised_on: dispute?.raised_on || todayIso(),
    due_on: dispute ? dispute.due_on || '' : plus14()
  });
  const [lines, setLines] = useState<Line[] | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const picked = invoices.find((i) => i.id === form.invoice_id);
  const currency = picked?.currency || dispute?.currency || '';
  const balance = picked ? Number(picked.balance) : dispute ? Number(dispute.balance) : 0;

  // The invoice's lines, so particular lines can be disputed
  useEffect(() => {
    setLines(null);
    if (!form.invoice_id) return;
    let live = true;
    api.get(`/api/accounting/invoices/${form.invoice_id}`)
      .then((inv: any) => live && setLines((inv.line_items || []).map((l: any, index: number) => ({
        index, description: l.description, quantity: Number(l.quantity), unit_price: Number(l.unit_price),
        amount: Math.round(Number(l.quantity) * Number(l.unit_price) * 100) / 100
      }))))
      .catch(() => live && setLines([]));
    return () => { live = false; };
  }, [form.invoice_id]);

  const lineTotal = (lines || []).filter((l) => form.lines.includes(l.index)).reduce((a, l) => a + l.amount, 0);
  const toggle = (index: number) => setForm((now) => {
    const next = now.lines.includes(index) ? now.lines.filter((x) => x !== index) : [...now.lines, index].sort((a, b) => a - b);
    const total = (lines || []).filter((l) => next.includes(l.index)).reduce((a, l) => a + l.amount, 0);
    return { ...now, lines: next, amount: total ? String(Math.min(Math.round(total * 100) / 100, balance || total)) : now.amount };
  });

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('accounting', 'dispute_save', {
          p_id: dispute?.id || null,
          p_data: { ...form, lines: form.scope === 'lines' ? form.lines : [], amount: form.amount || null }
        });
        toast.success(dispute ? 'Saved' : 'Dispute raised', { detail: dispute ? undefined : 'Reminders for this invoice are paused until it is settled.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={dispute ? `Edit ${dispute.reference}` : 'Raise a dispute'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        {dispute ? (
          <p className="muted">On {dispute.invoice_number} for {dispute.customer}, {money(dispute.balance, dispute.currency)} owed.</p>
        ) : (
          <label>Invoice
            <select required value={form.invoice_id} onChange={(e) => setForm((now) => ({ ...now, invoice_id: e.target.value, lines: [], amount: '' }))}>
              <option value="">Choose an unpaid invoice</option>
              {invoices.map((i) => <option key={i.id} value={i.id}>{i.number}, {i.customer}, {money(i.balance, i.currency)} owed</option>)}
            </select>
            {invoices.length === 0 && <span className="muted small">No unpaid invoices without a dispute.</span>}
          </label>
        )}

        <div className="form-grid">
          <label>Reason
            <select required value={form.reason} onChange={(e) => set('reason', e.target.value)}>
              <option value="">Choose a reason</option>
              {Object.entries(REASONS).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
            </select>
          </label>
          <label>Disputed
            <select value={form.scope} onChange={(e) => set('scope', e.target.value)}>
              <option value="invoice">The whole invoice</option>
              <option value="lines">Particular lines</option>
            </select>
          </label>
        </div>

        {form.scope === 'lines' && form.invoice_id && (
          lines === null ? <span role="status" aria-label="Loading lines"><SkeletonText lines={2} /></span> : (
            <fieldset>
              <legend>Lines in dispute</legend>
              <div className={g.checks}>
                {lines.map((l) => (
                  <label key={l.index}>
                    <input type="checkbox" checked={form.lines.includes(l.index)} onChange={() => toggle(l.index)} />
                    <span>{l.description || `Line ${l.index + 1}`}, {l.quantity} x {money(l.unit_price, currency)} = {money(l.amount, currency)}</span>
                  </label>
                ))}
              </div>
              {form.lines.length > 0 && <span className="muted small">Selected lines come to {money(lineTotal, currency)} before tax.</span>}
            </fieldset>
          )
        )}

        <div className="form-grid">
          <label>Amount in dispute{currency ? ` (${currency})` : ''}
            <input type="number" min="0.01" step="0.01" max={balance || undefined} value={form.amount} placeholder={balance ? String(balance) : ''} onChange={(e) => set('amount', e.target.value)} />
            <span className="muted small">{form.scope === 'invoice' ? 'Leave blank for the whole balance.' : 'Fills in from the lines; change it if the customer disputes part of a line.'}</span>
          </label>
          <PersonSelect people={people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          <label>Raised on<input type="date" required max={todayIso()} value={form.raised_on} onChange={(e) => set('raised_on', e.target.value)} /></label>
          <label>Settle by<input type="date" value={form.due_on} min={form.raised_on} onChange={(e) => set('due_on', e.target.value)} /></label>
        </div>

        <div className="form-grid">
          <label>Customer contact<input maxLength={200} value={form.contact_name} onChange={(e) => set('contact_name', e.target.value)} placeholder="Who raised it" /></label>
          <label>Email<input type="email" maxLength={200} value={form.contact_email} onChange={(e) => set('contact_email', e.target.value)} /></label>
          <label>Phone<input type="tel" maxLength={50} value={form.contact_phone} onChange={(e) => set('contact_phone', e.target.value)} /></label>
        </div>
        <label>What the customer said<textarea maxLength={4000} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Three bottles arrived broken" /></label>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{dispute ? 'Save' : 'Raise dispute'}</button></div>
      </form>
    </Modal>
  );
}
