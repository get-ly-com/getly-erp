import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import k from '@/styles/spend.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

// Spend requests: someone asks for a company card, a budget or a higher card limit, and an owner, admin or
// accountant approves or declines it. Approving a card adds it, approving a limit raises it on the card.
export default function SpendRequests() {
  return <AppShell><RequestsApp /></AppShell>;
}

const KIND: Record<string, string> = { card: 'Company card', budget: 'Budget', limit: 'Higher limit' };
const PERIOD: Record<string, string> = { one_off: 'one off', month: 'a month', quarter: 'a quarter', year: 'a year' };
const STATUS: Record<string, [string, string]> = {
  pending: ['pending', 'Waiting'], approved: ['approved', 'Approved'], declined: ['rejected', 'Declined'], withdrawn: ['inactive', 'Withdrawn']
};
const BLANK = { id: '', employee_id: '', kind: 'card', card_id: '', amount: '', period: 'month', purpose: '', needed_by: '' };

function RequestsApp() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [form, setForm] = useState<typeof BLANK | null>(null);
  const [deciding, setDeciding] = useState<any>(null);
  const [show, setShow] = useState<'waiting' | 'all'>('waiting');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc('spend', 'spend_requests')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const newRequest = () => setForm({ ...BLANK, employee_id: data?.people[0]?.id || '' });
  const head = (
    <div className="page-head">
      <div>
        <h1>Spend requests</h1>
        <p className="muted">Ask for a company card, a budget or a higher limit. An owner, admin or accountant decides, and an approved card or limit is set up straight away.</p>
      </div>
      {data && data.people.length > 0 && <button type="button" className="primary" onClick={newRequest}>New request</button>}
    </div>
  );
  if (error) return <div className="stack"><SpendNav />{head}<ErrorNotice title="Spend requests didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><SpendNav />{head}<SkeletonStats count={3} /><SkeletonTable rows={4} columns={5} /></div>;

  const list = data.requests.filter((r: any) => show === 'all' || r.status === 'pending');
  const waiting = data.requests.filter((r: any) => r.status === 'pending');
  const toDecide = waiting.filter((r: any) => !r.mine);

  const withdraw = (r: any) => run(async () => {
    if (!(await confirmDialog(`Withdraw request ${r.number}?`))) return;
    try { await rpc('spend', 'withdraw_spend_request', { p_id: r.id }); toast.success('Request withdrawn'); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });
  const remove = (r: any) => run(async () => {
    if (!(await confirmDialog(`Delete request ${r.number}? This can’t be undone. Any card it set up stays.`))) return;
    try { await rpc('spend', 'delete_spend_request', { p_id: r.id }); toast.success('Request deleted'); await load(); }
    catch (err: any) { toast.error('That didn’t work', { detail: err.message }); }
  });

  return (
    <div className="stack">
      <SpendNav />
      {head}
      {data.people.length === 0 && <p className="notice">To ask for spend, your sign-in needs to be linked to your employee record in HR.</p>}

      <div className="stats">
        <div className="card"><span className="stat-label">Waiting</span><span className="stat-value">{waiting.length}</span></div>
        {data.can_decide && <div className="card"><span className="stat-label">For you to decide</span><span className="stat-value">{toDecide.length}</span></div>}
        <div className="card"><span className="stat-label">Approved this year</span><span className="stat-value">{money(data.requests.filter((r: any) => r.status === 'approved' && r.decided_at && new Date(r.decided_at).getFullYear() === new Date().getFullYear()).reduce((n: number, r: any) => n + Number(r.approved_amount || 0), 0))}</span></div>
      </div>

      <div className="card table-wrap">
        <div className="row" style={{ justifyContent: 'space-between', flexWrap: 'wrap', gap: 8, marginBottom: 8 }}>
          <h2 style={{ margin: 0 }}>Requests</h2>
          <div className="row" style={{ gap: 6 }}>
            <button type="button" className={show === 'waiting' ? 'small primary' : 'small'} onClick={() => setShow('waiting')} aria-pressed={show === 'waiting'}>Waiting</button>
            <button type="button" className={show === 'all' ? 'small primary' : 'small'} onClick={() => setShow('all')} aria-pressed={show === 'all'}>All</button>
          </div>
        </div>
        {list.length === 0 ? (
          <EmptyState compact icon="money" title={show === 'waiting' ? 'Nothing waiting' : 'No requests yet'} line="Requests for cards, budgets and higher limits show up here."
            action={data.people.length > 0 ? { label: 'New request', onClick: newRequest } : undefined} />
        ) : (
          <table className={k.collapse}>
            <thead><tr><th>Request</th><th className={k.lo}>For</th><th className="num">Amount</th><th>Status</th><th /></tr></thead>
            <tbody>
              {list.map((r: any) => {
                const [tone, label] = STATUS[r.status] || ['', r.status];
                return (
                  <tr key={r.id}>
                    <td className="wrap"><strong>{KIND[r.kind]}</strong> <span className="muted">#{r.number}</span>
                      <div className="muted small">{r.purpose}</div>
                      {r.card_name && <div className="muted small">Card {r.card_name}{r.kind === 'limit' && r.card_limit ? `, limit now ${money(r.card_limit)}` : ''}</div>}
                      {r.needed_by && <div className="muted small">Needed by {formatDate(r.needed_by)}</div>}
                    </td>
                    <td className={k.lo}>{r.employee_name}<div className="muted small">Asked {formatDate(r.created_at)}{r.requested_by_name && r.requested_by_name !== r.employee_name ? ` by ${r.requested_by_name}` : ''}</div></td>
                    <td className="num">{money(r.amount)}{r.kind !== 'limit' && <div className="muted small">{PERIOD[r.period]}</div>}
                      {r.status === 'approved' && Number(r.approved_amount) !== Number(r.amount) && <div className="small">Approved {money(r.approved_amount)}</div>}</td>
                    <td><span className={`badge ${tone}`}>{label}</span>
                      {r.decided_by_name && <div className="muted small">{r.decided_by_name}{r.decision_note ? `: ${r.decision_note}` : ''}</div>}</td>
                    <td className="num">
                      {r.status === 'pending' && data.can_decide && !r.mine && <button type="button" className="small primary" onClick={() => setDeciding(r)}>Decide</button>}
                      {r.status === 'pending' && r.mine && <>
                        <button type="button" className="ghost small" onClick={() => setForm({ id: r.id, employee_id: r.employee_id, kind: r.kind, card_id: r.card_id || '', amount: String(r.amount), period: r.period, purpose: r.purpose, needed_by: r.needed_by || '' })}>Edit</button>
                        <button type="button" className="ghost small" disabled={busy} onClick={() => withdraw(r)}>Withdraw</button>
                      </>}
                      {(data.can_decide || (r.mine && r.status !== 'approved' && r.status !== 'pending')) && <button type="button" className="ghost small" disabled={busy} onClick={() => remove(r)}>Delete</button>}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        )}
      </div>

      {form && <RequestForm initial={form} data={data} onClose={() => setForm(null)} onSaved={() => { setForm(null); load(); }} />}
      {deciding && <DecideForm request={deciding} cards={data.cards.filter((c: any) => c.employee_id === deciding.employee_id)} onClose={() => setDeciding(null)} onDone={() => { setDeciding(null); load(); }} />}
    </div>
  );
}

function RequestForm({ initial, data, onClose, onSaved }: { initial: typeof BLANK; data: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState(initial);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const set = (key: keyof typeof BLANK, value: string) => setForm((f) => ({ ...f, [key]: value }));
  const cards = data.cards.filter((c: any) => c.employee_id === form.employee_id);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      setProblem('');
      try {
        await rpc('spend', 'save_spend_request', {
          p_id: form.id || null,
          p_data: { employee_id: form.employee_id, kind: form.kind, card_id: form.kind === 'limit' ? form.card_id : null, amount: Number(form.amount),
            period: form.period, purpose: form.purpose, needed_by: form.needed_by || null }
        });
        toast.success(form.id ? 'Request updated' : 'Request sent', { detail: form.id ? undefined : 'Owners, admins and accountants have been told.' });
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };

  return (
    <Modal title={form.id ? 'Edit request' : 'New spend request'} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>For
            <select required value={form.employee_id} onChange={(e) => setForm({ ...form, employee_id: e.target.value, card_id: '' })}>
              {data.people.map((p: any) => <option key={p.id} value={p.id}>{p.name}{p.me ? ' (me)' : ''}</option>)}
            </select>
          </label>
          <label>I need
            <select value={form.kind} onChange={(e) => set('kind', e.target.value)}>
              <option value="card">A company card</option>
              <option value="budget">A budget</option>
              <option value="limit">A higher limit on a card</option>
            </select>
          </label>
          {form.kind === 'limit' && (
            <label>Card
              <select required value={form.card_id} onChange={(e) => set('card_id', e.target.value)}>
                <option value="">{cards.length ? 'Choose a card' : 'No cards for this person'}</option>
                {cards.map((c: any) => <option key={c.id} value={c.id}>{c.name} ••{c.last4}{(c.monthly_limit || c.card_limit) ? `, limit ${money(c.monthly_limit || c.card_limit)}` : ''}</option>)}
              </select>
            </label>
          )}
          <label>{form.kind === 'limit' ? 'New limit' : form.kind === 'card' ? 'Card limit' : 'Amount'} ({data.currency})
            <input type="number" min="0.01" step="0.01" required value={form.amount} onChange={(e) => set('amount', e.target.value)} />
          </label>
          {form.kind !== 'limit' && (
            <label>How often
              <select value={form.period} onChange={(e) => set('period', e.target.value)}>
                <option value="month">A month</option><option value="quarter">A quarter</option><option value="year">A year</option><option value="one_off">One off</option>
              </select>
            </label>
          )}
          <label>Needed by<input type="date" min={today()} value={form.needed_by} onChange={(e) => set('needed_by', e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>What it is for<textarea required rows={2} maxLength={500} value={form.purpose} onChange={(e) => set('purpose', e.target.value)} placeholder="e.g. client visits in the north region" /></label>
        </div>
        <ErrorNotice message={problem} />
        <div className="form-actions"><button className="primary" disabled={busy}>{form.id ? 'Save' : 'Send request'}</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function DecideForm({ request, cards, onClose, onDone }: { request: any; cards: any[]; onClose: () => void; onDone: () => void }) {
  const [amount, setAmount] = useState(String(request.amount));
  const [note, setNote] = useState('');
  const [cardMode, setCardMode] = useState<'new' | 'existing'>(cards.length ? 'existing' : 'new');
  const [card, setCard] = useState({ id: cards[0]?.id || '', name: '', last4: '', network: 'visa' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();

  const decide = (decision: 'approve' | 'decline') => run(async () => {
    setProblem('');
    try {
      const extra = request.kind === 'card'
        ? (cardMode === 'existing' ? { card_id: card.id } : { name: card.name, last4: card.last4, network: card.network })
        : {};
      await rpc('spend', 'decide_spend_request', { p_id: request.id, p_decision: decision, p_data: { amount: Number(amount), note, ...extra } });
      toast.success(decision === 'approve' ? 'Request approved' : 'Request declined',
        { detail: decision === 'approve' ? (request.kind === 'card' ? 'The card is set up with its limit.' : request.kind === 'limit' ? 'The card limit is raised.' : 'The budget is recorded.') : undefined });
      onDone();
    } catch (err: any) { setProblem(err.message); }
  });
  const submit = (e: FormEvent) => { e.preventDefault(); decide('approve'); };

  return (
    <Modal title={`${KIND[request.kind]} for ${request.employee_name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p style={{ marginTop: 0 }}>{request.purpose}</p>
        <p className="muted small">Asked for {money(request.amount)}{request.kind !== 'limit' ? ` ${PERIOD[request.period]}` : ''}{request.card_name ? ` on ${request.card_name}` : ''}.</p>
        <div className="form-grid">
          <label>Approve<input type="number" min="0.01" step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
          {request.kind === 'card' && (
            <label>Card
              <select value={cardMode} onChange={(e) => setCardMode(e.target.value as 'new' | 'existing')}>
                <option value="new">Add the card the bank issued</option>
                {cards.length > 0 && <option value="existing">Use a card this person already has</option>}
              </select>
            </label>
          )}
          {request.kind === 'card' && cardMode === 'existing' && (
            <label>Which card
              <select value={card.id} onChange={(e) => setCard({ ...card, id: e.target.value })}>
                {cards.map((c) => <option key={c.id} value={c.id}>{c.name} ••{c.last4}{c.issued ? ' (virtual)' : ''}</option>)}
              </select>
            </label>
          )}
          {request.kind === 'card' && cardMode === 'new' && <>
            <label>Card name<input maxLength={60} value={card.name} onChange={(e) => setCard({ ...card, name: e.target.value })} placeholder="Sales team Visa" /></label>
            <label>Last 4 digits<input inputMode="numeric" pattern="[0-9]{4}" maxLength={4} value={card.last4} onChange={(e) => setCard({ ...card, last4: e.target.value.replace(/\D/g, '') })} /></label>
            <label>Network
              <select value={card.network} onChange={(e) => setCard({ ...card, network: e.target.value })}>
                <option value="visa">Visa</option><option value="mastercard">Mastercard</option><option value="amex">Amex</option><option value="other">Other</option>
              </select>
            </label>
          </>}
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Needed if you decline" /></label>
        </div>
        {request.kind === 'card' && <p className="muted small">For a virtual card, issue it on Cards first, then choose “Use a card this person already has”.</p>}
        {request.kind === 'limit' && request.card_is_issued && <p className="muted small">This is a virtual card, so the monthly limit changes and is checked on every purchase.</p>}
        <ErrorNotice message={problem} />
        <div className="form-actions">
          <button className="primary" disabled={busy}>Approve</button>
          <button type="button" className="danger" disabled={busy} onClick={() => decide('decline')}>Decline</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
