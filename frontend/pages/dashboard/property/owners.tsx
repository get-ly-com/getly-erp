import Link from 'next/link';
import { FormEvent, ReactNode, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import { confirmDialog } from '@/components/ConfirmDialog';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PropertyNav, { PersonField, books, styles as s, usePeople } from '@/components/property/kit';
import { isoDate, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';

export default function OwnersPage() {
  return (
    <AppShell>
      <Owners />
    </AppShell>
  );
}

type Box = { kind: 'setup' | 'pay' | 'cost' | 'statement'; p: any } | { kind: 'review'; r: any } | null;

function Owners() {
  const account = useAccount();
  const { data, error, reload } = useRpc<any>('accounting', 'property_owners_overview');
  const [box, setBox] = useState<Box>(null);
  if (!data)
    return (
      <div className="stack">
        <PropertyNav />
        {/can only view/.test(error || '') ? (
          <EmptyState
            icon="company"
            title="Only the accounts team can open this page"
            line="Ask an owner or admin of your company if you need to see it."
          />
        ) : error ? (
          <ErrorNotice title="Owners didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={5} columns={5} />
        )}
      </div>
    );
  const m = (n: number) => money(n, data.currency);
  const managed = data.properties.filter((p: any) => p.managed);
  const due = managed.reduce((sum: number, p: any) => sum + Number(p.to_pay), 0);
  const saved = (said: string) => {
    setBox(null);
    toast.success(said);
    reload();
  };
  const manager = account?.isManager;
  return (
    <div className="stack">
      <PageHead
        title="Owners and rent"
        line="Collect rent for owners, take your fee, pay them the rest and send a statement."
      />
      <PropertyNav />
      <p className="small">
        Also in Accounting: <Link href="/dashboard/accounting/rent-roll">Rent roll</Link>,{' '}
        <Link href="/dashboard/accounting/unit-board">Unit availability</Link>,{' '}
        <Link href="/dashboard/accounting/instalments">Instalment plans</Link>
      </p>
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {data.properties.length === 0 ? (
        <EmptyState
          icon="company"
          title="No rental properties yet"
          line="Add the building, its units and leases on the rent roll. Then set who owns it here."
          action={{ label: 'Open the rent roll', href: '/dashboard/accounting/rent-roll' }}
        />
      ) : (
        <>
          <div className="stats">
            <div className="card">
              <span className="muted small">Ready to pay owners</span>
              <strong>{m(due)}</strong>
            </div>
            <div className="card">
              <span className="muted small">Rent received this month</span>
              <strong>{m(managed.reduce((sum: number, p: any) => sum + Number(p.rent_month), 0))}</strong>
            </div>
            <div className="card">
              <span className="muted small">Leases ending in 90 days</span>
              <strong>{data.renewals.length}</strong>
            </div>
          </div>
          <section className="card">
            <h2>Properties you manage for owners</h2>
            <ul className={s.list}>
              {data.properties.map((p: any) => (
                <li key={p.id}>
                  <div className={s.grow}>
                    <strong>{p.name}</strong>
                    <span className="muted small">
                      {p.managed
                        ? `Owner: ${p.owner}. Fee ${Number(p.fee_percent)}%${Number(p.keep_back) ? `, ${m(p.keep_back)} kept back` : ''}`
                        : 'No owner set'}
                    </span>
                  </div>
                  {p.managed && (
                    <div style={{ textAlign: 'right' }}>
                      <strong>{m(p.to_pay)}</strong>
                      <div className="muted small">to pay, balance {m(p.balance)}</div>
                    </div>
                  )}
                  <div className={s.row}>
                    {p.managed && (
                      <>
                        <button className="small" onClick={() => setBox({ kind: 'statement', p })}>
                          Statement
                        </button>
                        {manager && (
                          <>
                            <button className="small" onClick={() => setBox({ kind: 'cost', p })}>
                              Add a cost
                            </button>
                            <button
                              className="small primary"
                              disabled={Number(p.to_pay) <= 0}
                              onClick={() => setBox({ kind: 'pay', p })}
                            >
                              Pay owner
                            </button>
                          </>
                        )}
                      </>
                    )}
                    {manager && (
                      <button className="small" onClick={() => setBox({ kind: 'setup', p })}>
                        {p.managed ? 'Terms' : 'Set the owner'}
                      </button>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          </section>
          <section className="card">
            <h2>Leases to renew</h2>
            {data.renewals.length === 0 ? (
              <p className="muted">No lease ends in the next 90 days.</p>
            ) : (
              <ul className={s.list}>
                {data.renewals.map((r: any) => (
                  <li key={r.lease_id}>
                    <div className={s.grow}>
                      <strong>
                        {r.property}, {r.unit}
                      </strong>
                      <span className="small">{r.tenant}</span>
                    </div>
                    <div className={s.grow}>
                      <span>{m(r.rent)}</span>
                      {r.market_rent && <span className="muted small">Market rent {m(r.market_rent)}</span>}
                    </div>
                    <span className={r.days < 0 ? s.todo : 'small'}>
                      {r.days < 0
                        ? `Ended ${formatDate(r.end_date)}`
                        : `Ends ${formatDate(r.end_date)}, ${r.days} days`}
                    </span>
                    {manager && (
                      <button className="small" onClick={() => setBox({ kind: 'review', r })}>
                        Review rent
                      </button>
                    )}
                  </li>
                ))}
              </ul>
            )}
          </section>
        </>
      )}
      {box?.kind === 'setup' && (
        <Setup p={box.p} currency={data.currency} onClose={() => setBox(null)} onSaved={() => saved('Terms saved')} />
      )}
      {box?.kind === 'cost' && (
        <Cost p={box.p} currency={data.currency} onClose={() => setBox(null)} onSaved={() => saved('Cost added')} />
      )}
      {box?.kind === 'pay' && (
        <Pay
          p={box.p}
          currency={data.currency}
          accounts={data.cash_accounts}
          onClose={() => setBox(null)}
          onSaved={() => saved('Payment recorded in the books')}
        />
      )}
      {box?.kind === 'review' && (
        <Review
          r={box.r}
          currency={data.currency}
          onClose={() => setBox(null)}
          onSaved={() => saved('Lease updated')}
        />
      )}
      {box?.kind === 'statement' && (
        <Statement
          p={box.p}
          manager={Boolean(manager)}
          onClose={() => {
            setBox(null);
            reload();
          }}
        />
      )}
    </div>
  );
}

function FormBox({
  title,
  label,
  onClose,
  onSave,
  onSaved,
  children,
}: {
  title: string;
  label: string;
  onClose: () => void;
  onSave: () => Promise<unknown>;
  onSaved: () => void;
  children: ReactNode;
}) {
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const send = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await onSave();
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={send} className="stack">
        {children}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy}>
            {busy ? 'Saving…' : label}
          </button>
        </div>
      </form>
    </Modal>
  );
}
type FormProps = { currency: string; onClose: () => void; onSaved: () => void };

function Setup({ p, currency, ...rest }: FormProps & { p: any }) {
  const people = usePeople();
  const [f, setF] = useState({
    owner_contact_id: p.owner_id || '',
    fee_percent: String(Number(p.fee_percent ?? 5)),
    keep_back: String(Number(p.keep_back ?? 0)),
    starts_on: p.starts_on || today(),
    fee_from: '',
  });
  const paid = p.last_paid_on; // once the owner has been paid, only the fee from a later day on can change
  return (
    <FormBox
      title={`Terms for ${p.name}`}
      label="Save terms"
      {...rest}
      onSave={() => books('save_property_owner', { p_property: p.id, p_data: f })}
    >
      <PersonField
        label="Owner"
        required
        value={f.owner_contact_id}
        onChange={(v) => setF({ ...f, owner_contact_id: v })}
        people={people}
        known={p.owner}
      />
      <label>
        Your fee (% of rent received)
        <input
          type="number"
          min={0}
          max={100}
          step="0.01"
          required
          value={f.fee_percent}
          onChange={(e) => setF({ ...f, fee_percent: e.target.value })}
        />
      </label>
      {paid && Number(f.fee_percent) !== Number(p.fee_percent) && (
        <label>
          New fee applies to rent received from
          <input type="date" value={f.fee_from} onChange={(e) => setF({ ...f, fee_from: e.target.value })} />
          <span className="muted small">
            Has to be after {formatDate(paid)}, the last payment to the owner. Leave empty for the first day possible.
          </span>
        </label>
      )}
      <label>
        Always keep back for repairs ({currency})
        <input
          type="number"
          min={0}
          step="0.01"
          required
          value={f.keep_back}
          onChange={(e) => setF({ ...f, keep_back: e.target.value })}
        />
      </label>
      <label>
        Count rent received from
        <input
          type="date"
          required
          disabled={Boolean(paid)}
          value={f.starts_on}
          onChange={(e) => setF({ ...f, starts_on: e.target.value })}
        />
      </label>
    </FormBox>
  );
}

function Cost({ p, currency, ...rest }: FormProps & { p: any }) {
  const [f, setF] = useState({ date: today(), description: '', amount: '' });
  return (
    <FormBox
      title={`Cost for ${p.name}`}
      label="Add cost"
      {...rest}
      onSave={() =>
        books('add_property_owner_cost', {
          p_property: p.id,
          p_date: f.date,
          p_description: f.description,
          p_amount: Number(f.amount),
        })
      }
    >
      <p className="muted small">
        This takes the amount off what the owner is due. Record the supplier’s bill in Accounting as usual.
      </p>
      <label>
        What for
        <input
          required
          maxLength={300}
          value={f.description}
          onChange={(e) => setF({ ...f, description: e.target.value })}
          placeholder="Air conditioning repair, unit 1204"
        />
      </label>
      <label>
        Amount ({currency})
        <input
          type="number"
          min={0.01}
          step="0.01"
          required
          value={f.amount}
          onChange={(e) => setF({ ...f, amount: e.target.value })}
        />
      </label>
      <label>
        Date
        <input
          type="date"
          required
          max={today()}
          value={f.date}
          onChange={(e) => setF({ ...f, date: e.target.value })}
        />
      </label>
    </FormBox>
  );
}

function Pay({ p, currency, accounts, ...rest }: FormProps & { p: any; accounts: { id: string; name: string }[] }) {
  const [f, setF] = useState({ amount: String(p.to_pay), date: today(), account: accounts[0]?.id || '', note: '' });
  return (
    <FormBox
      title={`Pay ${p.owner}`}
      label="Record payment"
      {...rest}
      onSave={() =>
        books('pay_property_owner', {
          p_property: p.id,
          p_amount: Number(f.amount),
          p_date: f.date,
          p_cash_account: f.account,
          p_note: f.note || null,
        })
      }
    >
      <p className="muted small">
        Send the money from your bank first. This records it in the books and on the owner’s statement.
      </p>
      <label>
        Amount ({currency})
        <input
          type="number"
          min={0.01}
          max={p.to_pay}
          step="0.01"
          required
          value={f.amount}
          onChange={(e) => setF({ ...f, amount: e.target.value })}
        />
      </label>
      <label>
        Paid on
        <input
          type="date"
          required
          max={today()}
          value={f.date}
          onChange={(e) => setF({ ...f, date: e.target.value })}
        />
      </label>
      <label>
        Paid from
        <select required value={f.account} onChange={(e) => setF({ ...f, account: e.target.value })}>
          {accounts.map((a) => (
            <option key={a.id} value={a.id}>
              {a.name}
            </option>
          ))}
        </select>
      </label>
      <label>
        Note
        <input
          maxLength={300}
          value={f.note}
          onChange={(e) => setF({ ...f, note: e.target.value })}
          placeholder="Bank reference"
        />
      </label>
    </FormBox>
  );
}

function Review({ r, currency, ...rest }: FormProps & { r: any }) {
  const next = () => {
    const d = new Date(`${r.end_date}T12:00`);
    d.setFullYear(d.getFullYear() + 1);
    return isoDate(d);
  };
  const [f, setF] = useState({ rent: String(r.market_rent || r.rent), end: next(), note: '' });
  const change = Number(r.rent) ? Math.round((Number(f.rent) / Number(r.rent) - 1) * 1000) / 10 : 0;
  return (
    <FormBox
      title={`${r.tenant}, ${r.unit}`}
      label="Update lease"
      {...rest}
      onSave={() =>
        books('review_rental_lease', {
          p_lease: r.lease_id,
          p_rent: Number(f.rent),
          p_end: f.end || null,
          p_note: f.note || null,
        })
      }
    >
      <p>
        Now {money(r.rent, currency)}
        {r.market_rent ? `. Market rent is ${money(r.market_rent, currency)}` : ''}.
      </p>
      <label>
        New rent ({currency})
        <input
          type="number"
          min={0.01}
          step="0.01"
          required
          value={f.rent}
          onChange={(e) => setF({ ...f, rent: e.target.value })}
        />
      </label>
      <p className="muted small">
        {change === 0 ? 'No change in rent' : `${Math.abs(change)}% ${change > 0 ? 'more' : 'less'} than now`}. Check
        your local limit on rent rises and the notice you must give. The new rent applies from the next rent invoice.
      </p>
      <label>
        New end date
        <input type="date" value={f.end} onChange={(e) => setF({ ...f, end: e.target.value })} />
      </label>
      <label>
        Note
        <input maxLength={500} value={f.note} onChange={(e) => setF({ ...f, note: e.target.value })} />
      </label>
    </FormBox>
  );
}

function Statement({ p, manager, onClose }: { p: any; manager: boolean; onClose: () => void }) {
  const [range, setRange] = useState(() => {
    const d = new Date();
    return { p_from: isoDate(new Date(d.getFullYear(), d.getMonth(), 1)), p_to: today() };
  });
  const {
    data: x,
    error,
    reload,
  } = useRpc<any>(
    'accounting',
    'get_property_owner_statement',
    { p_property: p.id, ...range },
    !range.p_from || !range.p_to,
  );
  const undo = async (line: any) => {
    const payout = line.kind === 'payout';
    if (
      !(await confirmDialog(
        payout
          ? 'Undo this payment? The books are put back with a reversing entry.'
          : 'Remove this cost from the statement?',
        { confirmLabel: payout ? 'Undo payment' : 'Remove cost' },
      ))
    )
      return;
    try {
      await books(payout ? 'reverse_property_owner_payout' : 'remove_property_owner_cost', { p_id: line.ref });
      toast.success(payout ? 'Payment undone' : 'Cost removed');
      reload();
    } catch (err: any) {
      toast.error('That didn’t work', { detail: err.message });
    }
  };
  const m = (n: number) => money(n, x?.currency);
  return (
    <Modal title={`Statement for ${p.owner}`} onClose={onClose} wide>
      <div className="stack">
        <div className="form-grid">
          <label>
            From
            <input type="date" value={range.p_from} onChange={(e) => setRange({ ...range, p_from: e.target.value })} />
          </label>
          <label>
            To
            <input type="date" value={range.p_to} onChange={(e) => setRange({ ...range, p_to: e.target.value })} />
          </label>
        </div>
        {error && <ErrorNotice message={error} onRetry={reload} />}
        {!x ? (
          !error && <SkeletonTable rows={4} columns={3} />
        ) : (
          <>
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>Date</th>
                    <th>Detail</th>
                    <th className="num">Amount</th>
                    <th />
                  </tr>
                </thead>
                <tbody>
                  <tr>
                    <td>{formatDate(x.from)}</td>
                    <td>Balance brought forward</td>
                    <td className="num">{m(x.opening)}</td>
                    <td />
                  </tr>
                  {x.lines.map((l: any, i: number) => (
                    <tr key={`${l.ref}${i}`}>
                      <td>{formatDate(l.date)}</td>
                      <td>{l.detail}</td>
                      <td className="num">{m(l.amount)}</td>
                      <td>
                        {manager &&
                          (l.kind === 'payout' ||
                            (l.kind === 'cost' && !x.lines.slice(i + 1).some((n: any) => n.kind === 'payout'))) && (
                            <button className="small" onClick={() => undo(l)}>
                              {l.kind === 'payout' ? 'Undo' : 'Remove'}
                            </button>
                          )}
                      </td>
                    </tr>
                  ))}
                  <tr>
                    <td>{formatDate(x.to)}</td>
                    <td>
                      <strong>Balance held for the owner</strong>
                    </td>
                    <td className="num">
                      <strong>{m(x.totals.closing)}</strong>
                    </td>
                    <td />
                  </tr>
                </tbody>
              </table>
            </div>
            <p className="muted small">
              Rent {m(x.totals.rent)}, fee {m(x.totals.fee)}, costs {m(x.totals.cost)}, paid out {m(x.totals.payout)}.
            </p>
            <div>
              <Link
                className="button"
                href={`/dashboard/property/print/${p.id}?as=statement&from=${range.p_from}&to=${range.p_to}`}
              >
                Print or save as PDF
              </Link>
            </div>
          </>
        )}
      </div>
    </Modal>
  );
}
