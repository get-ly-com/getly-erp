import { useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import { day } from '@/lib/partnerMoney';
import { FLAGS, type Flag, type Funnel, type Inbox, KIND_SHORT, reasonText } from '@/lib/partnerScale';
import { countryName } from '@/lib/shieldScreen';

type Act = (fn: () => Promise<unknown>, done?: string) => Promise<boolean>;
type Call = <T>(name: string, params?: Record<string, unknown>) => Promise<T>;

// Everything the rules could not decide. When this is empty the network is running by itself.
export default function PartnerInbox({ inbox, act, call }: { inbox: Inbox; act: Act; call: Call }) {
  const quiet = !inbox.review_count && !inbox.flag_count && !inbox.intros && !inbox.emails.failed && inbox.agreement;
  return (
    <>
      <section>
        <h2>Needs you</h2>
        {quiet && <p>Nothing. New partners, leads, reminders and commission are running by themselves.</p>}
        {!inbox.agreement && <p className="notice" role="status">Publish the partner agreement under Settings. Until then no partner can accept it, get leads, or be paid.</p>}
        {inbox.intros > 0 && <p>{inbox.intros} partner{inbox.intros === 1 ? '' : 's'} asked you to introduce a customer. See “Leads and deals”.</p>}
        {inbox.emails.failed > 0 && <p>{inbox.emails.failed} email{inbox.emails.failed === 1 ? '' : 's'} could not be sent{inbox.emails.error && ` (${inbox.emails.error.slice(0, 160)})`}.{' '}
          <button onClick={() => act(() => call('admin_retry_emails'), 'They are waiting to be sent again')}>Try again</button></p>}
        {!inbox.emails.failed && inbox.emails.error && inbox.emails.waiting > 0 && <p className="muted">Emails are delayed and are tried again: {inbox.emails.error.slice(0, 160)}</p>}
      </section>
      {inbox.flags.length > 0 && <Flags flags={inbox.flags} count={inbox.flag_count} act={act} call={call} />}
      {inbox.review.length > 0 && <Review inbox={inbox} act={act} call={call} />}
      <Progress funnel={inbox.funnel} joined={inbox.joined} />
    </>
  );
}

function Flags({ flags, count, act, call }: { flags: Flag[]; count: number; act: Act; call: Call }) {
  const [notes, setNotes] = useState<Record<string, string>>({});
  return (
    <section>
      <h3>Look at before paying ({count})</h3>
      <p className="muted">These partners get no payouts and no leads until you say it is fine.</p>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th>Partner</th><th>What we noticed</th><th>Since</th><th>If it is fine</th></tr></thead>
        <tbody>{flags.map((f) => (
          <tr key={f.id}><td>{f.partner}<br /><small className="muted">{f.email}</small></td><td><b>{FLAGS[f.kind] || f.kind}</b><br />{f.detail}</td><td>{day(f.created_at)}</td>
            <td><form style={{ display: 'flex', gap: 8 }} onSubmit={(e) => { e.preventDefault(); act(() => call('admin_clear_flag', { p_id: f.id, p_note: notes[f.id] }), `${f.partner} is no longer held for this`); }}>
              <input required aria-label={`Why ${f.partner} is fine`} placeholder="Why is it fine?" maxLength={200} value={notes[f.id] || ''} onChange={(e) => setNotes({ ...notes, [f.id]: e.target.value })} />
              <button type="submit">It is fine</button></form></td></tr>
        ))}</tbody>
      </table></div>
    </section>
  );
}

function Review({ inbox, act, call }: { inbox: Inbox; act: Act; call: Call }) {
  const [picked, setPicked] = useState<string[]>([]);
  const ids = picked.filter((id) => inbox.review.some((a) => a.id === id));
  const decide = async (status: 'active' | 'rejected') => {
    const what = `${ids.length} application${ids.length === 1 ? '' : 's'}`;
    if (!(await confirmDialog(status === 'active' ? `Approve ${what}? They get a welcome email.` : `Turn down ${what}?`, { confirmLabel: status === 'active' ? 'Approve' : 'Turn down' }))) return;
    if (await act(() => call('admin_bulk_status', { p_ids: ids, p_status: status }), status === 'active' ? 'Approved' : 'Turned down')) setPicked([]);
  };
  return (
    <section>
      <h3>Applications to decide ({inbox.review_count})</h3>
      <div style={{ display: 'flex', gap: 8, margin: '8px 0' }}>
        <button disabled={!ids.length} onClick={() => decide('active')}>Approve {ids.length || ''}</button>
        <button disabled={!ids.length} onClick={() => decide('rejected')}>Turn down {ids.length || ''}</button>
      </div>
      <div style={{ overflowX: 'auto' }}><table>
        <thead><tr><th><input type="checkbox" aria-label="Choose all shown" checked={ids.length === inbox.review.length} onChange={(e) => setPicked(e.target.checked ? inbox.review.map((a) => a.id) : [])} /></th>
          <th>Company</th><th>Kind</th><th>Country</th><th>Why it waits</th><th>What they said</th></tr></thead>
        <tbody>{inbox.review.map((a) => (
          <tr key={a.id}>
            <td><input type="checkbox" aria-label={`Choose ${a.company_name}`} checked={ids.includes(a.id)} onChange={(e) => setPicked(e.target.checked ? [...ids, a.id] : ids.filter((x) => x !== a.id))} /></td>
            <td>{a.company_name}<br /><small className="muted">{a.email}{a.website && <><br />{a.website}</>}</small></td><td>{KIND_SHORT[a.kind]}</td><td>{countryName(a.home_country)}</td>
            <td className="wrap">{reasonText(a.review_reasons)}</td><td className="wrap">{a.notes ? a.notes.slice(0, 200) : '—'}</td></tr>
        ))}</tbody>
      </table></div>
      {inbox.review_count > inbox.review.length && <p className="muted">The oldest {inbox.review.length} are shown. The rest follow as you decide.</p>}
    </section>
  );
}

const STEPS: [keyof Funnel, string][] = [['applied', 'Applied'], ['approved', 'Approved'], ['signed_in', 'Signed in'], ['agreed', 'Accepted the agreement'], ['first_deal', 'Has a customer or deal'], ['earning', 'Has a paying customer']];
function Progress({ funnel, joined }: { funnel: Funnel; joined: Inbox['joined'] }) {
  const top = Math.max(funnel.applied, 1);
  const recent = joined.slice(-4).reduce((n, w) => n + w.partners, 0);
  return (
    <section>
      <h2>How far partners get</h2>
      <p className="muted">{recent.toLocaleString()} joined in the last four weeks.</p>
      <div style={{ overflowX: 'auto' }}><table style={{ maxWidth: 620 }}><thead><tr><th>Step</th><th className="num">Partners</th><th className="num">Of all</th></tr></thead>
        <tbody>{STEPS.map(([key, label]) => <tr key={key}><td>{label}</td><td className="num">{funnel[key].toLocaleString()}</td><td className="num">{Math.round((funnel[key] / top) * 100)}%</td></tr>)}</tbody></table></div>
    </section>
  );
}
