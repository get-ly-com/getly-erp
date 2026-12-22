import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import PropertyNav, { agentChoices, Facts, Photo, crm, styles as s } from '@/components/property/kit';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, queryId, today } from '@/lib/api';
import { wholeMoney } from '@/lib/property';
import useSubmit from '@/lib/useSubmit';

export default function DealPage() {
  const id = queryId(useRouter().query.id);
  return <AppShell>{id ? <Deal key={id} id={id} /> : <SkeletonTable rows={6} columns={3} />}</AppShell>;
}

function Deal({ id }: { id: string }) {
  const account = useAccount();
  const { data: d, error, reload } = useRpc<any>('crm', 'get_property_deal', { p_id: id });
  const [box, setBox] = useState<'money' | 'complete' | 'cancel' | null>(null);
  const [step, setStep] = useState('');
  const { busy, run } = useSubmit();
  if (!d)
    return (
      <div className="stack">
        <PropertyNav />
        {error ? (
          <ErrorNotice title="This deal didn’t load" message={error} onRetry={reload} />
        ) : (
          <SkeletonTable rows={6} columns={3} />
        )}
      </div>
    );
  const open = d.status === 'open';
  const act = (task: () => Promise<unknown>, said?: string) =>
    run(async () => {
      try {
        await task();
        if (said) toast.success(said);
        await reload();
      } catch (err: any) {
        toast.error('That didn’t work', { detail: err.message });
      }
    });
  const left = d.steps.filter((x: any) => x.required && !x.done_at).length;
  const done = () => {
    setBox(null);
    reload();
  };
  return (
    <div className="stack">
      <PageHead title={d.listing.title} line={`${d.buyer}, ${wholeMoney(d.price, d.currency)}`}>
        {open && account?.isManager && (
          <>
            <button onClick={() => setBox('cancel')}>Cancel deal</button>
            <button
              className="primary"
              disabled={left > 0}
              title={left ? `${left} required steps left` : undefined}
              onClick={() => setBox('complete')}
            >
              Complete deal
            </button>
          </>
        )}
      </PageHead>
      <PropertyNav />
      {error && <ErrorNotice message={error} onRetry={reload} />}
      {!open && (
        <p className="card">
          {d.status === 'completed'
            ? `Completed on ${formatDate(d.completed_on)}.`
            : `Cancelled.${d.cancel_reason ? ` ${d.cancel_reason}` : ''}`}
        </p>
      )}
      <div className={s.columns}>
        <section className="card">
          <h2>Steps to completion</h2>
          {open && (
            <p className="muted small">
              {left
                ? `${left} required step${left === 1 ? '' : 's'} left before this can complete.`
                : 'All required steps are done.'}
            </p>
          )}
          <ul className={s.steps}>
            {d.steps.map((x: any) => (
              <li key={x.id} className={x.done_at ? s.isDone : ''}>
                <label>
                  <input
                    type="checkbox"
                    checked={Boolean(x.done_at)}
                    disabled={busy || !open || !account?.canEdit}
                    onChange={(e) =>
                      act(() =>
                        crm('set_property_deal_step', { p_step: x.id, p_done: e.target.checked, p_due: x.due_on }),
                      )
                    }
                  />
                  <span>
                    {x.name}
                    {x.required && !x.done_at && <span className="muted small"> (required)</span>}
                  </span>
                </label>
                {x.done_at ? (
                  <span className="muted small">
                    {x.done_by ? `${x.done_by}, ` : ''}
                    {formatDate(x.done_at.slice(0, 10))}
                  </span>
                ) : (
                  <DueDate
                    key={x.due_on || 'none'}
                    name={x.name}
                    due={x.due_on || ''}
                    disabled={busy || !open || !account?.canEdit}
                    onSave={(due) =>
                      act(() => crm('set_property_deal_step', { p_step: x.id, p_done: false, p_due: due || null }))
                    }
                  />
                )}
              </li>
            ))}
          </ul>
          {open && account?.canEdit && (
            <form
              className={s.linkBox}
              onSubmit={(e) => {
                e.preventDefault();
                if (step.trim())
                  act(() =>
                    crm('add_property_deal_step', { p_deal: id, p_name: step.trim(), p_required: false }).then(() =>
                      setStep(''),
                    ),
                  );
              }}
            >
              <input
                aria-label="New step"
                placeholder="Add a step"
                maxLength={200}
                value={step}
                onChange={(e) => setStep(e.target.value)}
              />
              <button disabled={busy || !step.trim()}>Add</button>
            </form>
          )}
        </section>
        <div className="stack">
          <section className="card">
            <div className={s.frame} style={{ marginBottom: 'var(--s-4)' }}>
              <Photo src={d.listing.photo} alt={d.listing.title} />
            </div>
            <Facts
              items={[
                [
                  'Property',
                  <Link key="l" href={`/dashboard/property/listings/${d.listing_id}`}>
                    Ref {d.listing.number}
                  </Link>,
                ],
                [
                  'Buyer',
                  <Link key="b" href={`/dashboard/crm/contact/${d.buyer_contact_id}`}>
                    {d.buyer}
                  </Link>,
                ],
                ['Owner', d.listing.owner],
                ['Agreed price', wholeMoney(d.price, d.currency)],
                ['Aiming for', d.target_date && formatDate(d.target_date)],
              ]}
            />
          </section>
          <section className="card">
            <div className={s.between}>
              <h2>Commission</h2>
              {d.status !== 'cancelled' && account?.isManager && (
                <button className="small" onClick={() => setBox('money')}>
                  Edit
                </button>
              )}
            </div>
            <p>
              <strong>{money(d.commission, d.currency)}</strong>{' '}
              <span className="muted">paid by the {d.commission_from === 'owner' ? 'owner' : 'buyer'}</span>
            </p>
            {d.invoice && (
              <p>
                Invoice <Link href={`/dashboard/accounting/invoices/${d.invoice.id}`}>{d.invoice.number}</Link> (
                {d.invoice.status})
              </p>
            )}
            {d.shares.length === 0 ? (
              <p className="muted">Not shared out yet.</p>
            ) : (
              <ul className={s.list}>
                {d.shares.map((x: any) => (
                  <li key={x.id}>
                    <div className={s.grow}>
                      <strong>{x.person}</strong>
                      <span className="muted small">
                        {Number(x.percent)}%, {money(x.amount, d.currency)}
                      </span>
                    </div>
                    {x.paid_on ? (
                      <span className="badge paid">Paid {formatDate(x.paid_on)}</span>
                    ) : (
                      d.status === 'completed' &&
                      account?.isManager && (
                        <button
                          className="small"
                          disabled={busy}
                          onClick={() =>
                            act(
                              () => crm('mark_property_share_paid', { p_share: x.id, p_date: today() }),
                              'Marked as paid',
                            )
                          }
                        >
                          Mark as paid
                        </button>
                      )
                    )}
                  </li>
                ))}
              </ul>
            )}
          </section>
        </div>
      </div>
      {box === 'money' && <MoneyForm deal={d} onClose={() => setBox(null)} onSaved={done} />}
      {box === 'complete' && <CompleteForm deal={d} onClose={() => setBox(null)} onSaved={done} />}
      {box === 'cancel' && <CancelForm id={id} onClose={() => setBox(null)} onSaved={done} />}
    </div>
  );
}

function useSave(onSaved: () => void) {
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const save = (task: () => Promise<unknown>, said: string) => (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      setError('');
      try {
        await task();
        toast.success(said);
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };
  return { error, busy, save };
}

type Share = { id?: string; person: string; user_id: string; percent: string; paid_on: string | null };

function MoneyForm({ deal: d, onClose, onSaved }: { deal: any; onClose: () => void; onSaved: () => void }) {
  const { data: team } = useRpc<any>('crm', 'property_listings_overview');
  const [f, setF] = useState({
    commission: String(d.commission),
    commission_from: d.commission_from,
    target_date: d.target_date || '',
  });
  const [shares, setShares] = useState<Share[]>(
    d.shares.map((x: any) => ({
      id: x.id,
      person: x.person,
      user_id: x.user_id || '',
      percent: String(Number(x.percent)),
      paid_on: x.paid_on,
    })),
  );
  const { error, busy, save } = useSave(onSaved);
  const set = (i: number, part: Partial<Share>) => setShares(shares.map((x, n) => (n === i ? { ...x, ...part } : x)));
  const total = shares.reduce((sum, x) => sum + Number(x.percent || 0), 0);
  return (
    <Modal title="Commission" onClose={onClose} wide>
      <form
        onSubmit={save(() => crm('save_property_deal', { p_id: d.id, p_data: { ...f, shares } }), 'Saved')}
        className="stack"
      >
        <div className="form-grid">
          <label>
            Commission ({d.currency})
            <input
              type="number"
              min={0}
              step="0.01"
              required
              value={f.commission}
              onChange={(e) => setF({ ...f, commission: e.target.value })}
            />
          </label>
          <label>
            Paid by
            <select value={f.commission_from} onChange={(e) => setF({ ...f, commission_from: e.target.value })}>
              <option value="owner">Owner</option>
              <option value="buyer">Buyer</option>
            </select>
          </label>
          <label>
            Aim to complete
            <input type="date" value={f.target_date} onChange={(e) => setF({ ...f, target_date: e.target.value })} />
          </label>
        </div>
        <h3>Who gets a share</h3>
        {shares.map((x, i) => (
          <div key={i} className="form-grid" style={{ alignItems: 'end' }}>
            <label>
              Teammate
              <select
                disabled={Boolean(x.paid_on)}
                value={x.user_id}
                onChange={(e) =>
                  set(i, {
                    user_id: e.target.value,
                    person: team?.agents.find((a: any) => a.id === e.target.value)?.name || x.person,
                  })
                }
              >
                <option value="">Someone outside the team</option>
                {(team ? agentChoices(team.agents, x.user_id, x.person) : []).map((a) => (
                  <option key={a.id} value={a.id}>
                    {a.name}
                  </option>
                ))}
              </select>
            </label>
            <label>
              Name
              <input
                required
                maxLength={120}
                disabled={Boolean(x.paid_on)}
                value={x.person}
                onChange={(e) => set(i, { person: e.target.value })}
              />
            </label>
            <label>
              Share (%)
              <input
                type="number"
                required
                min={0.01}
                max={100}
                step="0.01"
                disabled={Boolean(x.paid_on)}
                value={x.percent}
                onChange={(e) => set(i, { percent: e.target.value })}
              />
            </label>
            {x.paid_on ? (
              <span className="muted small">Paid</span>
            ) : (
              <button type="button" onClick={() => setShares(shares.filter((_, n) => n !== i))}>
                Remove
              </button>
            )}
          </div>
        ))}
        <div className={s.between}>
          <button
            type="button"
            onClick={() => setShares([...shares, { person: '', user_id: '', percent: '', paid_on: null }])}
          >
            Add a person
          </button>
          <span className={total > 100 ? s.todo : 'muted'}>
            {total}% shared, {Math.max(0, Math.round((100 - total) * 100) / 100)}% stays with the company
          </span>
        </div>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Cancel
          </button>
          <button className="primary" disabled={busy || total > 100}>
            {busy ? 'Saving…' : 'Save'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

function CompleteForm({ deal: d, onClose, onSaved }: { deal: any; onClose: () => void; onSaved: () => void }) {
  const [date, setDate] = useState(today());
  const [invoice, setInvoice] = useState(Number(d.commission) > 0);
  const { error, busy, save } = useSave(onSaved);
  return (
    <Modal title="Complete this deal" onClose={onClose}>
      <form
        onSubmit={save(
          () => crm('complete_property_deal', { p_id: d.id, p_date: date, p_invoice: invoice }),
          'Deal completed',
        )}
        className="stack"
      >
        <p>The listing closes and any other open offers on it are declined.</p>
        <label>
          Completed on
          <input type="date" required max={today()} value={date} onChange={(e) => setDate(e.target.value)} />
        </label>
        {Number(d.commission) > 0 && (
          <label className={s.check}>
            <input type="checkbox" checked={invoice} onChange={(e) => setInvoice(e.target.checked)} /> Draft an invoice
            to the {d.commission_from === 'owner' ? 'owner' : 'buyer'} for {money(d.commission, d.currency)}
          </label>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Not yet
          </button>
          <button className="primary" disabled={busy}>
            {busy ? 'Saving…' : 'Complete deal'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

function CancelForm({ id, onClose, onSaved }: { id: string; onClose: () => void; onSaved: () => void }) {
  const [reason, setReason] = useState('');
  const { error, busy, save } = useSave(onSaved);
  return (
    <Modal title="Cancel this deal" onClose={onClose}>
      <form
        onSubmit={save(() => crm('cancel_property_deal', { p_id: id, p_reason: reason }), 'Deal cancelled')}
        className="stack"
      >
        <p>The property goes back on the market.</p>
        <label>
          Why did it fall through?
          <textarea required rows={3} maxLength={500} value={reason} onChange={(e) => setReason(e.target.value)} />
        </label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button type="button" onClick={onClose}>
            Keep the deal
          </button>
          <button className="danger" disabled={busy}>
            {busy ? 'Saving…' : 'Cancel deal'}
          </button>
        </div>
      </form>
    </Modal>
  );
}

// Saves when the person leaves the box: while a date is being typed the browser reports half-typed years
function DueDate({
  name,
  due,
  disabled,
  onSave,
}: {
  name: string;
  due: string;
  disabled: boolean;
  onSave: (due: string) => void;
}) {
  return (
    <input
      type="date"
      aria-label={`Due date for ${name}`}
      style={{ width: 'auto' }}
      min="2000-01-01"
      defaultValue={due}
      disabled={disabled}
      onBlur={(e) => {
        if (e.target.value !== due && e.target.validity.valid) onSave(e.target.value);
      }}
    />
  );
}
