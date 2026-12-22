import { FormEvent, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import { addressList, BlockedEmail, EndDate, endOfDay, SigninAlerts, signinApi } from '@/lib/signinProtection';

// The parts of Sign-in protection added by migration 8767, and one sign-in at a time (8766)
type Act = (done: string, call: () => Promise<unknown>) => Promise<boolean>;
type Shared = { busy: boolean; act: Act };
type Person = { user_id: string; email: string; role: string };

const day = (iso: string) => new Date(iso).toLocaleDateString(undefined, { dateStyle: 'medium' });

export function BlockedEmails({ emails, busy, act }: Shared & { emails: BlockedEmail[] }) {
  const [form, setForm] = useState({ pattern: '', reason: '' });
  const add = async (e: FormEvent) => {
    e.preventDefault();
    if (await act('Email blocked', () => signinApi.blockEmail(form.pattern, form.reason))) setForm({ pattern: '', reason: '' });
  };
  const remove = async (b: BlockedEmail) => {
    if (await confirmDialog(`Allow ${b.pattern} to join again?`)) act('Removed from the list', () => signinApi.unblockEmail(b.id));
  };
  return (
    <section className="card stack" aria-labelledby="sp-emails">
      <h2 id="sp-emails">Blocked emails</h2>
      <p className="muted">These emails can&apos;t join this company, even with an invitation. For someone who is already in the company, block the person above.</p>
      <form className="stack" onSubmit={add}>
        <div className="form-grid">
          <label>Email, or @ and a domain
            <input required maxLength={320} placeholder="name@example.com or @example.com" value={form.pattern} onChange={(e) => setForm({ ...form, pattern: e.target.value })} />
          </label>
          <label>Reason
            <input required minLength={3} maxLength={300} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} />
          </label>
        </div>
        <div><button type="submit" className="btn primary" disabled={busy || !form.pattern.includes('@') || form.reason.trim().length < 3}>Block email</button></div>
      </form>
      {emails.length === 0 ? <EmptyState icon="lock" title="No emails are blocked" line="Blocked emails and domains show up here." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Email</th><th>Reason</th><th>Added</th><th><span className="sr-only">Action</span></th></tr></thead>
          <tbody>{emails.map((b) => (
            <tr key={b.id}>
              <td>{b.pattern.startsWith('@') ? `Everyone at ${b.pattern.slice(1)}` : b.pattern}</td><td className="muted">{b.reason}</td>
              <td>{day(b.created_at)}{b.created_by && <div className="muted">{b.created_by}</div>}</td>
              <td><button type="button" className="btn small ghost" disabled={busy} aria-label={`Remove ${b.pattern}`} onClick={() => remove(b)}>Remove</button></td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

export function EndDates({ dates, people, busy, act }: Shared & { dates: EndDate[]; people: Person[] }) {
  const [form, setForm] = useState({ user: '', day: '' });
  const add = async (e: FormEvent) => {
    e.preventDefault();
    if (await act('End date saved', () => signinApi.saveEndDate(form.user, endOfDay(form.day)))) setForm({ user: '', day: '' });
  };
  const canChange = new Set(people.map((p) => p.user_id));
  return (
    <section className="card stack" aria-labelledby="sp-ends">
      <h2 id="sp-ends">Login end dates</h2>
      <p className="muted">
        For contractors and temporary staff. Within 5 minutes of the end of their last day, the person moves to the block list above
        and can no longer open this company. Remove the block to let them back in.
      </p>
      <form className="stack" onSubmit={add}>
        <div className="form-grid">
          <label>Person
            <select required value={form.user} onChange={(e) => setForm({ ...form, user: e.target.value })}>
              <option value="">{people.length ? 'Choose…' : 'Nobody you can choose'}</option>
              {people.map((p) => <option key={p.user_id} value={p.user_id}>{p.email} ({p.role})</option>)}
            </select>
          </label>
          <label>Last day
            <input type="date" required value={form.day} onChange={(e) => setForm({ ...form, day: e.target.value })} />
          </label>
        </div>
        <div><button type="submit" className="btn primary" disabled={busy || !form.user || !form.day}>Save end date</button></div>
      </form>
      {dates.length === 0 ? <EmptyState icon="clock" title="Nobody has an end date" line="People with a last day show up here." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Role</th><th>Last day</th><th><span className="sr-only">Action</span></th></tr></thead>
          <tbody>{dates.map((d) => (
            <tr key={d.user_id}>
              <td>{d.email}</td><td>{d.role}</td><td>{day(d.ends_at)}</td>
              <td>{canChange.has(d.user_id) && <button type="button" className="btn small ghost" disabled={busy} aria-label={`Remove the end date for ${d.email}`}
                onClick={() => act('End date removed', () => signinApi.saveEndDate(d.user_id, null))}>Remove</button>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

export function OneSignin({ on, owner, busy, act }: Shared & { on: boolean; owner: boolean }) {
  const change = async () => {
    if (!on && !(await confirmDialog('Allow one sign-in at a time? Anyone signed in on two devices will be signed out of the older one.'))) return;
    act(on ? 'People can use several devices' : 'One sign-in at a time is on', () => signinApi.saveSingle(!on));
  };
  return (
    <section className="card stack" aria-labelledby="sp-one">
      <h2 id="sp-one">One sign-in at a time</h2>
      <p className="muted">
        When someone signs in on a new device, their older sign-in ends, including in their other companies. This applies to everyone, owners too.
        Someone who uses a phone and a computer will have to sign in again each time they switch.
      </p>
      <p>{on ? 'On: each person can be signed in on one device.' : 'Off: people can be signed in on several devices.'}</p>
      {owner ? <div><button type="button" className={`btn ${on ? 'ghost' : 'primary'}`} disabled={busy} onClick={change}>{on ? 'Turn off' : 'Turn on'}</button></div>
        : <p className="muted">Only an owner can change this.</p>}
    </section>
  );
}

const toDraft = (a: SigninAlerts) => ({
  lockouts: a.after_lockouts !== null, after: String(a.after_lockouts ?? 2), address: a.new_address, known: a.known.join('\n'), to: a.send_to || ''
});

export function AlertSettings({ alerts, managers, owner, busy, act }: Shared & { alerts: SigninAlerts; managers: Person[]; owner: boolean }) {
  const [draft, setDraft] = useState(() => toDraft(alerts));
  // Only when the saved values change, so another action on the page doesn't wipe what is being typed here
  const saved = JSON.stringify(alerts);
  useEffect(() => { setDraft(toDraft(JSON.parse(saved))); }, [saved]);
  const save = (e: FormEvent) => {
    e.preventDefault();
    act('Email settings saved', () => signinApi.saveAlerts({
      after_lockouts: draft.lockouts ? Number(draft.after) : null, new_address: draft.address, known: addressList(draft.known), send_to: draft.to || null
    }));
  };
  return (
    <section className="card stack" aria-labelledby="sp-alerts">
      <h2 id="sp-alerts">Emails about sign-ins</h2>
      <p className="muted">Sent by email and shown in notifications, at most 20 of each kind an hour. They cover sign-ins with a password on the ErpJoy sign-in page.</p>
      <form className="stack" onSubmit={save}>
        <fieldset disabled={!owner || busy} className="stack" style={{ border: 0, padding: 0, margin: 0 }}>
          <label className="check"><input type="checkbox" checked={draft.lockouts} onChange={(e) => setDraft({ ...draft, lockouts: e.target.checked })} /> When someone keeps getting locked out</label>
          <label className="check"><input type="checkbox" checked={draft.address} onChange={(e) => setDraft({ ...draft, address: e.target.checked })} /> When someone signs in from an address they haven&apos;t used before</label>
          <div className="form-grid" style={{ alignItems: 'start' }}>
            {draft.lockouts && (
              <label>Lockouts in 24 hours before an email
                <input type="number" required step={1} min={1} max={10} value={draft.after} onChange={(e) => setDraft({ ...draft, after: e.target.value })} />
              </label>
            )}
            <label>Send to
              <select value={draft.to} onChange={(e) => setDraft({ ...draft, to: e.target.value })}>
                <option value="">Every owner</option>
                {managers.map((m) => <option key={m.user_id} value={m.user_id}>{m.email} ({m.role})</option>)}
              </select>
            </label>
            {draft.address && (
              <label>Never email about these addresses
                <textarea rows={3} placeholder="Your office, such as 203.0.113.7 or 203.0.113.0/24" value={draft.known} onChange={(e) => setDraft({ ...draft, known: e.target.value })} />
              </label>
            )}
          </div>
          {owner && <div><button type="submit" className="btn primary">Save email settings</button></div>}
        </fieldset>
        {!owner && <p className="muted">Only an owner can change this.</p>}
      </form>
    </section>
  );
}
