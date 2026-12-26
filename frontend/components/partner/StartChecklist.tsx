import { type FormEvent, type ReactNode, useState } from 'react';
import { day } from '@/lib/partnerMoney';
import { LESSONS } from '@/lib/partnerTraining';
import { DEMO_DAYS, METHODS, type PayoutMethod, type StepKey, TO_LIST, type Work, doneCount, steps } from '@/lib/partnerWork';

// Runs one of the portal's functions and loads the page again. Answers false when it did not work.
export type Act = (fn: string, args?: Record<string, unknown>) => Promise<boolean>;

// Five steps that get a new partner to their first demo. A finished step can still be opened.
export default function StartChecklist({ work, act }: { work: Work; act: Act }) {
  const list = steps(work.start);
  const done = doneCount(work.start);
  const changed = Boolean(work.start.agreed && work.agreement && !work.agreement.signed);
  const [open, setOpen] = useState<StepKey | null>(list.find((s) => !s.done)?.key || null);
  const left = DEMO_DAYS - work.start.day;
  const body: Record<StepKey, ReactNode> = {
    agreement: <Agreement key={work.agreement?.version} work={work} act={act} />, payout: <Payout work={work} act={act} />, training: <Training done={work.start.trained} act={act} />,
    businesses: <Businesses work={work} act={act} />,
    demo: <p>Pick one business from your list and show them ErpJoy for 15 minutes. When you have a day for it, move the deal below to “Demo”. If you want us to join, email <a href="mailto:support@erpjoy.com">support@erpjoy.com</a>.</p>
  };
  return (
    <section className="card" style={{ margin: '16px 0' }}>
      <h2>{done === list.length ? 'You are ready to sell' : 'Get ready to sell'}</h2>
      <p className="muted">{done} of {list.length} done.{!work.start.demo && left > 0 && ` Try to give your first demo in the next ${left} day${left === 1 ? '' : 's'}.`}</p>
      {changed && <p className="notice" role="status">The partner agreement has changed. Please read and accept the new one.</p>}
      <ol style={{ listStyle: 'none', padding: 0, margin: 0 }}>
        {list.map((s) => (
          <li key={s.key} style={{ borderTop: '1px solid var(--border)' }}>
            <button type="button" className="ghost" aria-expanded={open === s.key} onClick={() => setOpen(open === s.key ? null : s.key)}
              style={{ width: '100%', justifyContent: 'flex-start', gap: 10, padding: '10px 4px', textAlign: 'left' }}>
              <span aria-hidden>{s.done ? '✓' : '○'}</span><span>{s.title}{s.key === 'businesses' && !s.done && ` (${work.start.listed} so far)`}</span>
              <span className="muted" style={{ marginLeft: 'auto', fontSize: 13 }}>{s.done ? 'Done' : 'To do'}</span>
            </button>
            {open === s.key && <div style={{ padding: '4px 4px 16px 30px' }}>{body[s.key]}</div>}
          </li>
        ))}
      </ol>
    </section>
  );
}

function useSaving() {
  const [busy, setBusy] = useState(false);
  const run = async (fn: () => Promise<boolean>) => { setBusy(true); try { return await fn(); } finally { setBusy(false); } };
  return { busy, run };
}

function Agreement({ work, act }: { work: Work; act: Act }) {
  const [name, setName] = useState('');
  const [read, setRead] = useState(false);
  const { busy, run } = useSaving();
  const a = work.agreement;
  if (!a) return <p>We are getting the agreement ready. You can do the training and your list of businesses now, and your partner link opens as soon as you have accepted it.</p>;
  return (
    <>
      <div tabIndex={0} role="region" aria-label="Partner agreement" style={{ whiteSpace: 'pre-wrap', maxHeight: 320, overflowY: 'auto', padding: 12, border: '1px solid var(--border)', borderRadius: 8, fontSize: 14 }}>{a.body}</div>
      {a.signed ? <p>Accepted by {a.signed.name} on {day(a.signed.at)}.</p> : (
        <form style={{ display: 'grid', gap: 10, maxWidth: 420, marginTop: 12 }}
          onSubmit={(e: FormEvent) => { e.preventDefault(); run(() => act('portal_agree', { p_version: a.version, p_name: name })); }}>
          <label>Your full name<input required minLength={2} maxLength={200} autoComplete="name" value={name} onChange={(e) => setName(e.target.value)} /></label>
          <label style={{ display: 'flex', gap: 8, alignItems: 'flex-start' }}>
            <input type="checkbox" required style={{ width: 'auto', marginTop: 3 }} checked={read} onChange={(e) => setRead(e.target.checked)} />
            <span>I have read this agreement and accept it for my company.</span>
          </label>
          <div><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Accept'}</button></div>
        </form>
      )}
    </>
  );
}

function Payout({ work, act }: { work: Work; act: Act }) {
  const [edit, setEdit] = useState(!work.payout);
  const [method, setMethod] = useState<PayoutMethod>(work.payout?.method || 'bank');
  const [name, setName] = useState(work.payout?.account_name || '');
  const [details, setDetails] = useState('');
  const { busy, run } = useSaving();
  if (!work.start.agreed) return <p>Accept the partner agreement first.</p>;
  if (work.payout && !edit) return (
    <p>{METHODS[work.payout.method]} to {work.payout.account_name}, {work.payout.hint}. Saved on {day(work.payout.changed_at)}. <button type="button" onClick={() => setEdit(true)}>Change</button></p>
  );
  return (
    <form style={{ display: 'grid', gap: 10, maxWidth: 420 }}
      onSubmit={async (e) => { e.preventDefault(); if (await run(() => act('portal_payout_details', { p_method: method, p_name: name, p_details: details }))) { setDetails(''); setEdit(false); } }}>
      <p className="muted" style={{ margin: 0 }}>We need this before we can send your commission. It is stored encrypted, and we email you when it changes.</p>
      <label>How<select value={method} onChange={(e) => { setMethod(e.target.value as PayoutMethod); setDetails(''); }}>
        {Object.entries(METHODS).map(([key, label]) => <option key={key} value={key}>{label}</option>)}</select></label>
      <label>Name on the account<input required minLength={2} maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
      {method === 'bank'
        ? <label>Bank name, account number or IBAN, and SWIFT code<textarea required rows={3} minLength={8} maxLength={500} autoComplete="off" value={details} onChange={(e) => setDetails(e.target.value)} /></label>
        : <label>Email of your {METHODS[method]} account<input required type="email" maxLength={200} value={details} onChange={(e) => setDetails(e.target.value)} /></label>}
      <p className="muted" style={{ margin: 0, fontSize: 13 }}>Never enter a card number, PIN or password.</p>
      <div style={{ display: 'flex', gap: 8 }}><button type="submit" className="primary" disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
        {work.payout && <button type="button" onClick={() => { setDetails(''); setEdit(false); }}>Keep the old one</button>}</div>
    </form>
  );
}

function Training({ done, act }: { done: boolean; act: Act }) {
  const { busy, run } = useSaving();
  return (
    <>
      <p className="muted">About ten minutes.</p>
      {LESSONS.map((l, i) => (
        <div key={l.title}><h3 style={{ marginBottom: 4 }}>{i + 1}. {l.title}</h3><ul style={{ marginTop: 0 }}>{l.points.map((p) => <li key={p}>{p}</li>)}</ul></div>
      ))}
      {!done && <button type="button" className="primary" disabled={busy} onClick={() => run(() => act('portal_trained'))}>I have read it</button>}
    </>
  );
}

function Businesses({ work, act }: { work: Work; act: Act }) {
  const [business, setBusiness] = useState('');
  const [trade, setTrade] = useState('');
  const { busy, run } = useSaving();
  return (
    <>
      <p>Businesses where you know the owner. Write the business name only, not people’s phone numbers or emails. Nobody else sees them as leads, and we never contact them.</p>
      <form style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'end' }}
        onSubmit={async (e) => { e.preventDefault(); const form = e.currentTarget; if (await run(() => act('portal_prospect', { p_action: 'add', p_value: business, p_trade: trade }))) { setBusiness(''); setTrade(''); form.reset(); } }}>
        <label>Business<input required minLength={2} maxLength={200} value={business} onChange={(e) => setBusiness(e.target.value)} /></label>
        <label>Trade (optional)<input maxLength={100} placeholder="cafe" value={trade} onChange={(e) => setTrade(e.target.value)} /></label>
        <button type="submit" disabled={busy}>Add</button>
      </form>
      {work.prospects.length > 0 && (
        <div style={{ overflowX: 'auto', marginTop: 12 }}><table><thead><tr><th>Business</th><th>Trade</th><th>Status</th><th /></tr></thead><tbody>
          {work.prospects.map((p) => (
            <tr key={p.id}><td>{p.business}</td><td>{p.trade || '—'}</td><td>{p.deal ? 'Has a deal' : p.contacted ? 'Contacted' : 'Not contacted yet'}</td>
              <td style={{ whiteSpace: 'nowrap' }}>{!p.contacted && <button type="button" className="small" onClick={() => act('portal_prospect', { p_action: 'contacted', p_value: p.id })}>Mark contacted</button>}{' '}
                <button type="button" className="small ghost" aria-label={`Remove ${p.business}`} onClick={() => act('portal_prospect', { p_action: 'remove', p_value: p.id })}>Remove</button></td></tr>
          ))}</tbody></table></div>
      )}
      {work.start.listed < TO_LIST && <p className="muted">{TO_LIST - work.start.listed} more to go.</p>}
    </>
  );
}
