import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import { PageHead } from '@/components/AccountingKit';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import SecurityNav from '@/components/SecurityNav';
import { AlertSettings, BlockedEmails, EndDates, OneSignin } from '@/components/SigninProtectionMore';
import Skeleton from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { blockable, endOfDay, LockoutRules, LoginLock, minutesText, SigninBlock, SigninMore, SigninProtection, signinApi } from '@/lib/signinProtection';
import useSubmit from '@/lib/useSubmit';

// Sign-in protection (migrations 8766 and 8767): who is locked out now, blocks, end dates, lockout settings and emails. Owners and admins only.
export default function SigninProtectionPage() {
  return <AppShell><SigninProtectionApp /></AppShell>;
}

const when = (iso: string) => new Date(iso).toLocaleString(undefined, { dateStyle: 'medium', timeStyle: 'short' });
type Act = (done: string, call: () => Promise<unknown>) => Promise<boolean>;

function SigninProtectionApp() {
  const [data, setData] = useState<SigninProtection | null>(null);
  const [more, setMore] = useState<SigninMore | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      const [main, rest] = await Promise.all([signinApi.load(), signinApi.more()]);
      setData(main); setMore(rest); setError('');
    }
    catch (e: any) { setError(e.message || 'Sign-in protection did not load.'); }
  }, []);
  useEffect(() => { load(); }, [load]);

  // One action at a time; true when it worked, so a form knows it can clear itself
  const act: Act = async (done, call) => {
    let ok = false;
    await run(async () => {
      try { await call(); ok = true; toast.success(done); await load(); }
      catch (e: any) { toast.error('That did not work', { detail: e.message }); }
    });
    return ok;
  };

  const head = (
    <>
      <PageHead title="Sign-in protection" line="Slow down password guessing, control who can sign in and for how long, and get told when something looks wrong." />
      <SecurityNav />
    </>
  );
  if (error && !(data && more)) return <div className="stack">{head}<ErrorNotice title="Sign-in protection didn't load" message={error} onRetry={load} /></div>;
  if (!data || !more) return <div className="stack">{head}<Skeleton height={220} /></div>;

  return (
    <div className="stack">
      {head}
      <Locks locks={data.locks} busy={busy} act={act} />
      <Blocks data={data} busy={busy} act={act} />
      <BlockedEmails emails={more.emails} busy={busy} act={act} />
      <EndDates dates={more.end_dates} people={blockable(data)} busy={busy} act={act} />
      <OneSignin on={more.single_session} owner={data.my_role === 'owner'} busy={busy} act={act} />
      <Rules rules={data.rules} busy={busy} act={act} />
      <AlertSettings alerts={more.alerts} managers={data.members.filter((m) => m.role === 'owner' || m.role === 'admin')}
        owner={data.my_role === 'owner'} busy={busy} act={act} />
    </div>
  );
}

const lockStatus = (l: LoginLock) => {
  if (l.active) return `Locked until ${when(l.ends_at)}`;
  if (l.released_at) return `Unlocked${l.released_by ? ` by ${l.released_by}` : ''}`;
  return 'Ended';
};

function Locks({ locks, busy, act }: { locks: LoginLock[]; busy: boolean; act: Act }) {
  return (
    <section className="card stack" aria-labelledby="sp-locks">
      <h2 id="sp-locks">Locked out</h2>
      <p className="muted">Your people who were locked out in the last 7 days. A lock only covers one address, so they can still sign in from another place.</p>
      {locks.length === 0 ? <EmptyState icon="lock" title="Nobody has been locked out" line="When someone enters too many wrong passwords, they show up here." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Address</th><th>Started</th><th className="num">Wrong passwords</th><th>Status</th><th><span className="sr-only">Action</span></th></tr></thead>
          <tbody>{locks.map((l) => (
            <tr key={l.id}>
              <td>{l.email}</td><td>{l.address || 'Unknown'}</td><td>{when(l.started_at)}</td><td className="num">{l.tries}</td>
              <td>{lockStatus(l)}{l.long_lock && <div className="muted">Longer lockout</div>}</td>
              <td>{l.active && <button type="button" className="btn small ghost" disabled={busy} aria-label={`Unlock ${l.email}`}
                onClick={() => act('Unlocked', () => signinApi.unlock(l.id))}>Unlock</button>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

const EMPTY_BLOCK = { kind: 'address' as 'address' | 'person', address: '', user: '', reason: '', day: '' };

function Blocks({ data, busy, act }: { data: SigninProtection; busy: boolean; act: Act }) {
  const owner = data.my_role === 'owner';
  const [form, setForm] = useState({ ...EMPTY_BLOCK, kind: (owner ? 'address' : 'person') as 'address' | 'person' });
  const people = blockable(data);
  const ready = form.reason.trim().length >= 3 && (form.kind === 'address' ? form.address.trim() !== '' : form.user !== '');

  const add = async (e: FormEvent) => {
    e.preventDefault();
    const ok = await act('Blocked', () => signinApi.addBlock({
      kind: form.kind, address: form.kind === 'address' ? form.address : undefined,
      user: form.kind === 'person' ? form.user : undefined, reason: form.reason, ends: endOfDay(form.day)
    }));
    if (ok) setForm({ ...EMPTY_BLOCK, kind: form.kind });
  };
  const remove = async (b: SigninBlock) => {
    if (await confirmDialog(`Let ${b.kind === 'person' ? b.email || 'this person' : b.address} back in?`)) act('Block removed', () => signinApi.removeBlock(b.id));
  };

  return (
    <section className="card stack" aria-labelledby="sp-blocks">
      <h2 id="sp-blocks">Block list</h2>
      <p className="muted">
        A blocked person is out of this company at once, even if they are signed in, and gets the same role back when the block ends.
        Their other companies are not touched. Owners are never blocked.
      </p>
      {owner && (
        <p className="muted">
          A blocked address can&apos;t open or change most company data. Some reports pass through our servers, and address blocks don&apos;t
          cover those yet, so to keep someone out for certain, block the person.{data.my_ip ? ` Your address now is ${data.my_ip}.` : ''}
        </p>
      )}
      <form className="stack" onSubmit={add}>
        <div className="form-grid">
          <label>Block
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value as 'address' | 'person' })}>
              {owner && <option value="address">An address or range</option>}<option value="person">A person</option>
            </select>
          </label>
          {form.kind === 'address' ? (
            <label>Address
              <input required maxLength={50} placeholder="203.0.113.7 or 203.0.113.0/24" value={form.address} onChange={(e) => setForm({ ...form, address: e.target.value })} />
            </label>
          ) : (
            <label>Person
              <select required value={form.user} onChange={(e) => setForm({ ...form, user: e.target.value })}>
                <option value="">{people.length ? 'Choose…' : 'Nobody you can block'}</option>
                {people.map((m) => <option key={m.user_id} value={m.user_id}>{m.email} ({m.role})</option>)}
              </select>
            </label>
          )}
          <label>Reason
            <input required minLength={3} maxLength={300} value={form.reason} onChange={(e) => setForm({ ...form, reason: e.target.value })} />
          </label>
          <label>Last day (empty = no end)
            <input type="date" value={form.day} onChange={(e) => setForm({ ...form, day: e.target.value })} />
          </label>
        </div>
        <div><button type="submit" className="btn primary" disabled={busy || !ready}>Block</button></div>
      </form>
      {data.blocks.length === 0 ? <EmptyState icon="lock" title="Nothing is blocked" line="Blocked addresses and people show up here." compact /> : (
        <div className="table-wrap"><table>
          <thead><tr><th>Blocked</th><th>Reason</th><th>Added</th><th>Ends</th><th><span className="sr-only">Action</span></th></tr></thead>
          <tbody>{data.blocks.map((b) => (
            <tr key={b.id}>
              <td>{b.kind === 'person' ? b.email || 'Removed person' : b.address}</td><td className="muted">{b.reason}</td>
              <td>{when(b.created_at)}{b.created_by && <div className="muted">{b.created_by}</div>}</td>
              <td>{b.ends_at ? when(b.ends_at) : 'No end'}</td>
              <td>{b.can_remove && <button type="button" className="btn small ghost" disabled={busy} aria-label={`Remove block on ${b.email || b.address}`} onClick={() => remove(b)}>Remove</button>}</td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
    </section>
  );
}

const FIELDS: { key: keyof LockoutRules; label: string; min: number; max: number; time?: boolean }[] = [
  { key: 'max_tries', label: 'Wrong passwords allowed in 15 minutes', min: 3, max: 20 },
  { key: 'lock_minutes', label: 'Lockout (minutes)', min: 5, max: 1440, time: true },
  { key: 'max_lockouts', label: 'Lockouts close together before a longer one', min: 1, max: 10 },
  { key: 'long_lock_minutes', label: 'Longer lockout (minutes)', min: 15, max: 10080, time: true },
  { key: 'reset_max', label: 'Password reset emails an hour', min: 2, max: 20 }
];

function Rules({ rules, busy, act }: { rules: LockoutRules; busy: boolean; act: Act }) {
  const [draft, setDraft] = useState<Record<keyof LockoutRules, string>>(() => toDraft(rules));
  // Only when the saved values change, so unlocking someone doesn't wipe what is being typed here
  const saved = JSON.stringify(rules);
  useEffect(() => { setDraft(toDraft(JSON.parse(saved))); }, [saved]);
  const save = (e: FormEvent) => {
    e.preventDefault();
    act('Settings saved', () => signinApi.saveRules(Object.fromEntries(FIELDS.map((f) => [f.key, Number(draft[f.key])])) as LockoutRules));
  };
  return (
    <section className="card stack" aria-labelledby="sp-rules">
      <h2 id="sp-rules">Lockout settings</h2>
      <p className="muted">
        These work on the ErpJoy sign-in page. Someone who belongs to several companies gets the strictest settings of them all.
        For stronger protection, also ask for two-step sign-in in <a href="/dashboard/access">Access</a>.
      </p>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          {FIELDS.map((f) => (
            <label key={f.key}>{f.label}
              <input type="number" required step={1} min={f.min} max={f.max} value={draft[f.key]} onChange={(e) => setDraft({ ...draft, [f.key]: e.target.value })} />
              {f.time && Number(draft[f.key]) >= 60 && <span className="muted small">{minutesText(Number(draft[f.key]))}</span>}
            </label>
          ))}
        </div>
        <div><button type="submit" className="btn primary" disabled={busy}>Save settings</button></div>
      </form>
    </section>
  );
}

const toDraft = (r: LockoutRules) => Object.fromEntries(FIELDS.map((f) => [f.key, String(r[f.key])])) as Record<keyof LockoutRules, string>;
