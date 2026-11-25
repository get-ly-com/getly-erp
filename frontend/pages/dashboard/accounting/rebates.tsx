import Link from 'next/link';
import { useRouter } from 'next/router';
import { FormEvent, ReactNode, useCallback, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { ListFilter, Meter, Person, PersonSelect, Pill, Stat, confirmDelete, day, hasText, money, num, openRow, todayIso, when } from '@/components/GovKit';
import Modal from '@/components/Modal';
import { SkeletonStats, SkeletonTable, SkeletonText } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import g from '@/styles/governance.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Rebates() {
  return <AppShell><RebatesApp /></AppShell>;
}

type Party = 'supplier' | 'customer';
type Status = 'draft' | 'active' | 'claimed' | 'cancelled';
type Method = 'credit' | 'cash' | 'offset';
type Calc = {
  value: number; qty: number; basis_volume: number; tier: number; rate: number | null; amount: number; tiers: number;
  next_threshold: number | null; next_rate: number | null; gap: number | null;
};
type Position = { as_of: string; days_elapsed: number; days_total: number; docs: number; actual: Calc; projected: Calc; accrual: number };
type Tier = { threshold: number; rate: number; label: string };
type Agreement = {
  id: string; reference: string; name: string; party_type: Party; party_id: string; party: string;
  period_start: string; period_end: string; basis: 'value' | 'quantity'; scope: 'all' | 'items' | 'categories';
  item_ids: string[]; category_ids: string[]; tier_mode: 'retrospective' | 'incremental'; rate_type: 'pct' | 'per_unit';
  accrual_method: 'projected' | 'achieved'; settlement: Method; auto_accrue: boolean; status: Status;
  owner_id: string | null; note: string; last_error: string | null; created_by: string | null; created_at: string;
  ended: boolean; tiers: Tier[]; position: Position | null; accrued: number; accrued_to: string | null;
  claim: { id: string; amount: number; claim_date: string; method: Method } | null; has_postings: boolean;
};
type Accrual = {
  id: string; as_of: string; volume_value: number; volume_qty: number; basis_volume: number; projected_volume: number;
  tier_reached: number; projected_tier: number; projected_rate: number | null; earned_to_date: number; projected_rebate: number;
  amount: number; auto: boolean; live: boolean; reversed_reason: 'accrual' | 'claim' | 'cancel' | null;
  entry_number: number | null; reversal_number: number | null; created_by: string | null; created_at: string;
};
type Doc = { kind: 'vendor_credit' | 'credit_note'; id: string; number: string; document_id: string; document_number: string; amount: number; currency: string; base: number };
type Claim = {
  id: string; claim_date: string; method: Method; volume_value: number; volume_qty: number; tier_reached: number;
  computed_amount: number; amount: number; documents: Doc[]; status: 'settled' | 'voided'; note: string;
  cash_account: string | null; entry_number: number | null; reversal_number: number | null; voided_at: string | null;
  created_by: string | null; created_at: string;
};
type OpenDoc = { id: string; number: string; date: string; balance: number; currency: string; rate: number };
type Detail = Agreement & { final: Position | null; accruals: Accrual[]; claims: Claim[]; open_documents: OpenDoc[]; lock_date: string | null };
type Named = { id: string; name: string };
type Data = {
  currency: string; can_manage: boolean; agreements: Agreement[];
  stats: { active: number; active_suppliers: number; active_customers: number; to_claim: number; receivable: number; payable: number };
  claimed: { supplier: number; customer: number; count: number };
  vendors: Named[]; customers: Named[]; items: { id: string; name: string; sku: string | null; category_id: string | null }[];
  categories: Named[]; cash_accounts: Named[]; people: Person[];
};

const STATUS: Record<Status, { label: string; tone: 'good' | 'warn' | 'info' | 'muted' }> = {
  draft: { label: 'Draft', tone: 'muted' }, active: { label: 'Active', tone: 'info' },
  claimed: { label: 'Claimed', tone: 'good' }, cancelled: { label: 'Cancelled', tone: 'muted' }
};
const METHOD: Record<Method, string> = { credit: 'Credit document', cash: 'Cash', offset: 'Offset against open balances' };
type View = 'active' | 'to_claim' | 'closed' | 'all';
const TITLE = 'Rebates';
const LINE = 'Volume rebates you earn from suppliers and rebate deals you give customers. Each month the expected rebate is accrued from posted bills and invoices, and at the period end you claim it with a credit, cash or an offset.';

const rateText = (rateType: 'pct' | 'per_unit', rate: number | null | undefined, currency: string) =>
  rate === null || rate === undefined ? '-' : rateType === 'pct' ? `${num(rate, 2).replace(/\.?0+$/, '')}%` : `${money(rate, currency)} per unit`;

const volumeText = (a: Agreement, v: number, currency: string) => (a.basis === 'value' ? money(v, currency) : `${num(v)} units`);

// "Spend 12,000 more to reach 3%"
function nextTierText(a: Agreement, c: Calc | undefined, currency: string) {
  if (!c) return 'Starts on ' + day(a.period_start);
  if (c.gap === null || c.next_rate === null) return c.tier ? 'Top tier reached' : 'No tiers set';
  const rate = rateText(a.rate_type, c.next_rate, currency);
  const gap = Number(c.gap);
  if (a.basis === 'value') {
    return a.party_type === 'supplier' ? `Spend ${money(gap, currency)} more to reach ${rate}` : `${money(gap, currency)} more in sales to reach ${rate}`;
  }
  return a.party_type === 'supplier' ? `Buy ${num(gap)} more units to reach ${rate}` : `${num(gap)} more units sold to reach ${rate}`;
}

function tierPct(c: Calc | undefined) {
  if (!c) return 0;
  if (c.next_threshold === null) return c.tier ? 100 : 0;
  return Number(c.next_threshold) > 0 ? (Number(c.basis_volume) / Number(c.next_threshold)) * 100 : 0;
}

const lastMonthEnd = () => {
  const t = new Date(`${todayIso()}T00:00:00`);
  const d = new Date(t.getFullYear(), t.getMonth(), 0);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
};

function RebatesApp() {
  const router = useRouter();
  const account = useAccount();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [openId, setOpenId] = useState<string | null>(null);
  const [editing, setEditing] = useState<Agreement | 'new' | null>(null);
  const [q, setQ] = useState('');
  const [view, setView] = useState<View>('active');
  const [version, setVersion] = useState(0);
  const [accrueAll, setAccrueAll] = useState(false);

  const load = useCallback(async () => {
    try { setData(await rpc<Data>('accounting', 'rebate_overview')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  const reload = () => { load(); setVersion((v) => v + 1); };
  useEffect(() => { if (typeof router.query.id === 'string') setOpenId(router.query.id); }, [router.query.id]);

  const canManage = !!data?.can_manage && account?.canEdit !== false;
  const head = (
    <PageHead title={TITLE} line={LINE}>
      {canManage && data && data.stats.active > 0 && <button onClick={() => setAccrueAll(true)}>Accrue all</button>}
      {canManage && data && <button className="primary" onClick={() => setEditing('new')}>New agreement</button>}
    </PageHead>
  );

  if (error && !data) return <div className="stack"><AccountingNav />{head}<ErrorNotice title="Rebates didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<div role="status" aria-label="Loading rebates" className="stack"><SkeletonStats count={4} /><SkeletonTable rows={5} columns={6} /></div></div>;

  const s = data.stats;
  const cur = data.currency;
  const matching = data.agreements.filter((a) => hasText(q, a.reference, a.name, a.party));
  const inView = (a: Agreement, v: View) => v === 'all' || (v === 'active' ? a.status === 'active' || a.status === 'draft'
    : v === 'to_claim' ? a.status === 'active' && a.ended : a.status === 'claimed' || a.status === 'cancelled');
  const shown = matching.filter((a) => inView(a, view));
  const count = (v: View) => matching.filter((a) => inView(a, v)).length;
  const open = data.agreements.find((a) => a.id === openId) || null;
  const close = () => { setOpenId(null); if (router.query.id) router.replace('/dashboard/accounting/rebates', undefined, { shallow: true }); };

  return (
    <div className="stack">
      <AccountingNav />
      {head}

      <div className="stats">
        <Stat label="Active agreements" value={s.active}
          note={s.active ? `${s.active_suppliers} with suppliers, ${s.active_customers} with customers${s.to_claim ? `. ${s.to_claim} ready to claim.` : ''}` : 'None running'}
          tone={s.to_claim ? 'warn' : undefined} />
        <Stat label="Rebates receivable" value={money(s.receivable, cur)} note="Accrued from suppliers, not yet claimed" />
        <Stat label="Rebates payable" value={money(s.payable, cur)} note="Accrued for customers, not yet settled" />
        <Stat label="Claimed in 12 months" value={money(Number(data.claimed.supplier) + Number(data.claimed.customer), cur)}
          note={data.claimed.count ? `${money(data.claimed.supplier, cur)} from suppliers, ${money(data.claimed.customer, cur)} to customers` : 'No claims yet'} />
      </div>

      <div className="card table-wrap">
        {data.agreements.length === 0 ? (
          <EmptyState icon="inbox" title="No rebate agreements" line="Add a supplier volume rebate or a customer rebate deal. Its progress and accruals update from your posted bills and invoices."
            action={canManage ? { label: 'New agreement', onClick: () => setEditing('new') } : undefined} />
        ) : (
          <>
            <ListFilter<View> q={q} onQ={setQ} placeholder="Search agreements" value={view} onChange={setView} shown={shown.length} noun="agreements"
              options={[{ value: 'active', label: `Running (${count('active')})` }, { value: 'to_claim', label: `To claim (${count('to_claim')})` },
                { value: 'closed', label: `Closed (${count('closed')})` }, { value: 'all', label: `All (${count('all')})` }]} />
            {shown.length === 0 ? (
              <EmptyState compact icon="inbox" title="No agreements match" line="Try another search or filter." action={{ label: 'Show all', onClick: () => { setQ(''); setView('all'); } }} />
            ) : (
              <table>
                <thead><tr><th>Agreement</th><th>Period</th><th className="num">Volume so far</th><th>Next tier</th><th className="num">Accrued</th><th>Status</th></tr></thead>
                <tbody>
                  {shown.map((a) => {
                    const c = a.position?.actual;
                    return (
                      <tr key={a.id} {...openRow(() => setOpenId(a.id))}>
                        <td className="wrap"><strong>{a.reference} {a.name}</strong><div className="muted small">{a.party_type === 'supplier' ? 'Supplier' : 'Customer'}: {a.party}</div></td>
                        <td>{day(a.period_start)}<div className="muted small">to {day(a.period_end)}</div></td>
                        <td className="num">{c ? volumeText(a, Number(c.basis_volume), cur) : '-'}<div className="muted small">{c && c.tier ? `Tier ${c.tier}, ${rateText(a.rate_type, c.rate, cur)}` : 'No tier yet'}</div></td>
                        <td className="wrap" style={{ minWidth: 180 }}>
                          {a.status === 'active' || a.status === 'draft' ? (
                            <>
                              <Meter pct={tierPct(c)} tone={c && c.next_threshold === null && c.tier ? 'good' : 'warn'} label={`${a.reference} progress to the next tier`} />
                              <span className="muted small">{nextTierText(a, c, cur)}</span>
                            </>
                          ) : a.claim ? <span className="muted small">Claimed {money(a.claim.amount, cur)} on {day(a.claim.claim_date)}</span> : <span className="muted small">-</span>}
                        </td>
                        <td className="num">{money(a.accrued, cur)}{a.accrued_to && <div className="muted small">to {day(a.accrued_to)}</div>}</td>
                        <td>
                          <Pill tone={a.status === 'active' && a.ended ? 'warn' : STATUS[a.status].tone}>{a.status === 'active' && a.ended ? 'Ready to claim' : STATUS[a.status].label}</Pill>
                          {a.last_error && <div className={`small ${g.bad}`}>Last accrual failed</div>}
                        </td>
                      </tr>
                    );
                  })}
                </tbody>
              </table>
            )}
          </>
        )}
      </div>

      <Drawer open={!!open} title={open ? `${open.reference} ${open.name}` : ''} subtitle={open ? `${open.party_type === 'supplier' ? 'Supplier' : 'Customer'}: ${open.party}` : ''} width={680}
        onClose={close} footer={open && canManage && (open.status === 'active' || open.status === 'draft') ? <button onClick={() => setEditing(open)}>Edit</button> : undefined}>
        {open && <AgreementDetail key={`${open.id}-${version}`} agreement={open} data={data} canManage={canManage} onChanged={reload} onDeleted={() => { close(); load(); }} />}
      </Drawer>

      {editing && (
        <AgreementForm agreement={editing === 'new' ? null : editing} data={data} onClose={() => setEditing(null)}
          onSaved={(id) => { setEditing(null); reload(); setOpenId(id); }} />
      )}
      {accrueAll && <AccrueForm title="Accrue every active agreement" onClose={() => setAccrueAll(false)} onDone={() => { setAccrueAll(false); reload(); }} />}
    </div>
  );
}

function AgreementDetail({ agreement, data, canManage, onChanged, onDeleted }: {
  agreement: Agreement; data: Data; canManage: boolean; onChanged: () => void; onDeleted: () => void;
}) {
  const [d, setD] = useState<Detail | null>(null);
  const [error, setError] = useState('');
  const [action, setAction] = useState<'accrue' | 'claim' | null>(null);
  const { busy, run } = useSubmit();
  const cur = data.currency;
  const name = (id: string | null) => data.people.find((p) => p.id === id)?.name || null;

  const load = useCallback(async () => {
    try { setD(await rpc<Detail>('accounting', 'rebate_detail', { p_id: agreement.id })); setError(''); } catch (err: any) { setError(err.message); }
  }, [agreement.id]);
  useEffect(() => { load(); }, [load]);

  const setStatus = (status: Status, done: string) => run(async () => {
    try { await rpc('accounting', 'rebate_set_status', { p_id: agreement.id, p_status: status }); toast.success(done); onChanged(); } catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });
  const cancel = async () => {
    if (typeof window !== 'undefined' && !(await confirmDialog(`Cancel ${agreement.reference}? Any accrual is reversed today.`))) return;
    setStatus('cancelled', 'Agreement cancelled');
  };
  const remove = () => {
    if (!confirmDelete(`${agreement.reference} and its tiers`)) return;
    run(async () => {
      try { await rpc('accounting', 'rebate_delete', { p_id: agreement.id }); toast.success('Agreement deleted'); onDeleted(); } catch (err: any) { toast.error('Couldn’t delete it', { detail: err.message }); }
    });
  };
  const voidClaim = async (c: Claim) => {
    if (typeof window !== 'undefined' && !(await confirmDialog('Void this claim? Its vendor credits or credit notes are voided, or its cash journal reversed, and the agreement reopens.'))) return;
    run(async () => {
      try { await rpc('accounting', 'rebate_void_claim', { p_claim: c.id }); toast.success('Claim voided', { detail: 'Accrue again to put the estimate back on the books.' }); onChanged(); } catch (err: any) { toast.error('Couldn’t void it', { detail: err.message }); }
    });
  };

  if (error) return <ErrorNotice message={error} onRetry={load} />;
  if (!d) return <div role="status" aria-label="Loading"><SkeletonText lines={8} /></div>;
  const pos = d.position;
  const c = pos?.actual;
  const p = pos?.projected;
  const unitWord = d.basis === 'value' ? (d.party_type === 'supplier' ? 'purchases' : 'sales') : (d.party_type === 'supplier' ? 'units bought' : 'units sold');

  return (
    <div className="stack">
      {d.last_error && <p className="notice">The last automatic accrual failed: {d.last_error}</p>}
      {d.status === 'active' && d.ended && <p className="notice">The period ended on {day(d.period_end)}. Claim the rebate to settle it and clear the accrual.</p>}

      <div className={g.section}>
        <dl className={g.kv}>
          {([
            ['Status', <Pill key="s" tone={STATUS[d.status].tone}>{STATUS[d.status].label}</Pill>],
            ['Period', `${day(d.period_start)} to ${day(d.period_end)}`],
            ['Counts', `${d.basis === 'value' ? 'Value' : 'Quantity'} of ${d.party_type === 'supplier' ? 'purchases (posted bills)' : 'sales (posted invoices)'}, ${d.scope === 'all' ? 'all lines'
              : d.scope === 'items' ? `${d.item_ids.length} chosen ${d.item_ids.length === 1 ? 'item' : 'items'}` : `${d.category_ids.length} chosen ${d.category_ids.length === 1 ? 'category' : 'categories'}`}`],
            ['Tiers apply', d.tier_mode === 'retrospective' ? 'Retrospective: the tier reached applies to all volume' : 'Incremental: each rate applies only to the volume in its band'],
            ['Accrues', `${d.accrual_method === 'projected' ? 'The projected year-end tier' : 'Only the tier reached so far'}${d.auto_accrue ? ', every month automatically' : ', when you run it'}`],
            ['Settles by', METHOD[d.settlement]],
            ['Owner', name(d.owner_id) || 'No one']
          ] as [string, ReactNode][]).map(([label, value]) => <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}
        </dl>
        {d.note && <p className="wrap">{d.note}</p>}
      </div>

      <div className={g.section}>
        <h4>Tiers</h4>
        <table>
          <thead><tr><th>Tier</th><th className="num">From</th><th className="num">Rebate</th><th></th></tr></thead>
          <tbody>
            {d.tiers.map((t, i) => (
              <tr key={t.threshold}>
                <td>Tier {i + 1}</td>
                <td className="num">{volumeText(d, Number(t.threshold), cur)}</td>
                <td className="num">{rateText(d.rate_type, t.rate, cur)}</td>
                <td>{c && c.tier === i + 1 ? <Pill tone="good">Reached</Pill> : p && p.tier === i + 1 ? <Pill tone="info">On track</Pill> : null}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>

      {pos && c && p && (
        <div className={g.section}>
          <h4>Where it stands on {day(pos.as_of)}</h4>
          <Meter pct={tierPct(c)} label="Progress to the next tier" />
          <p><strong>{nextTierText(d, c, cur)}</strong></p>
          <dl className={g.kv}>
            {([
              [`So far (${unitWord})`, `${volumeText(d, Number(c.basis_volume), cur)} from ${pos.docs} ${pos.docs === 1 ? 'document' : 'documents'}`],
              ['Earned at the tier reached', money(c.amount, cur)],
              ['Projected for the period', `${volumeText(d, Number(p.basis_volume), cur)}, tier ${p.tier || 'none'}, ${money(p.amount, cur)} rebate`],
              ['Accrual due now', `${money(pos.accrual, cur)} (${pos.days_elapsed} of ${pos.days_total} days)`],
              ['On the books', d.accrued_to ? `${money(d.accrued, cur)} to ${day(d.accrued_to)}` : 'Nothing accrued yet']
            ] as [string, ReactNode][]).map(([label, value]) => <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}
          </dl>
        </div>
      )}

      {canManage && (
        <div className="row-actions">
          {d.status === 'active' && <button className={d.ended ? '' : 'primary'} disabled={busy} onClick={() => setAction('accrue')}>Accrue now</button>}
          {d.status === 'active' && d.ended && <button className="primary" disabled={busy} onClick={() => setAction('claim')}>Claim rebate</button>}
          {d.status === 'draft' && <button className="primary" disabled={busy} onClick={() => setStatus('active', 'Agreement started')}>Start</button>}
          {d.status === 'cancelled' && <button disabled={busy} onClick={() => setStatus('active', 'Agreement reopened')}>Reopen</button>}
          {d.status === 'active' && <button disabled={busy} onClick={cancel}>Cancel agreement</button>}
          {!d.has_postings && <button className="danger" disabled={busy} onClick={remove}>Delete</button>}
        </div>
      )}

      <div className={g.section}>
        <h4>Claims</h4>
        {d.claims.length === 0 ? <p className="muted">No claim yet. Claim once the period has ended.</p> : (
          <ul className={g.list}>
            {d.claims.map((cl) => (
              <li key={cl.id}>
                <span style={{ flex: 1 }}>
                  <strong>{money(cl.amount, cur)} on {day(cl.claim_date)}</strong> <Pill tone={cl.status === 'settled' ? 'good' : 'muted'}>{cl.status === 'settled' ? 'Settled' : 'Voided'}</Pill>
                  <span className="muted small" style={{ display: 'block' }}>
                    {METHOD[cl.method]}. Earned {money(cl.computed_amount, cur)} at tier {cl.tier_reached || 'none'}.
                    {cl.documents.map((doc) => (
                      <span key={doc.id}> {doc.kind === 'vendor_credit' ? 'Vendor credit' : 'Credit note'} {doc.number} on{' '}
                        {doc.kind === 'credit_note' ? <Link href={`/dashboard/accounting/invoice/${doc.document_id}`}>{doc.document_number}</Link> : doc.document_number}{' '}
                        for {money(doc.amount, doc.currency)}.</span>
                    ))}
                    {cl.cash_account && ` Through ${cl.cash_account}, journal #${cl.entry_number}.`}
                    {cl.reversal_number && ` Accrual reversed in journal #${cl.reversal_number}.`}
                  </span>
                  {cl.note && <span className="wrap small">{cl.note}</span>}
                </span>
                {canManage && cl.status === 'settled' && <button className="small" disabled={busy} onClick={() => voidClaim(cl)}>Void</button>}
              </li>
            ))}
          </ul>
        )}
      </div>

      <div className={g.section}>
        <h4>Accrual history</h4>
        {d.accruals.length === 0 ? <p className="muted">No accruals yet. They run on the 1st of each month{d.auto_accrue ? '' : ' if automatic accrual is on'}, or use Accrue now.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr><th>To</th><th className="num">Volume</th><th className="num">Projected</th><th className="num">Accrued</th><th>Journal</th></tr></thead>
              <tbody>
                {d.accruals.map((r) => (
                  <tr key={r.id}>
                    <td>{day(r.as_of)}<div className="muted small">{r.auto ? 'Monthly run' : name(r.created_by) || 'Manual'}, {when(r.created_at)}</div></td>
                    <td className="num">{volumeText(d, Number(r.basis_volume), cur)}<div className="muted small">Tier {r.tier_reached || 'none'}, {money(r.earned_to_date, cur)}</div></td>
                    <td className="num">{volumeText(d, Number(r.projected_volume), cur)}<div className="muted small">Tier {r.projected_tier || 'none'}, {money(r.projected_rebate, cur)}</div></td>
                    <td className="num"><strong>{money(r.amount, cur)}</strong></td>
                    <td>
                      {r.entry_number ? `#${r.entry_number}` : <span className="muted">Nothing to post</span>}
                      <div className="muted small">{r.live ? 'Live' : r.reversed_reason === 'claim' ? `Reversed by the claim${r.reversal_number ? ` (#${r.reversal_number})` : ''}`
                        : r.reversed_reason === 'cancel' ? `Reversed on cancel${r.reversal_number ? ` (#${r.reversal_number})` : ''}` : `Replaced${r.reversal_number ? `, reversed in #${r.reversal_number}` : ''}`}</div>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </div>

      {action === 'accrue' && <AccrueForm agreement={d} title={`Accrue ${d.reference}`} onClose={() => setAction(null)} onDone={() => { setAction(null); onChanged(); }} />}
      {action === 'claim' && <ClaimForm agreement={d} data={data} onClose={() => setAction(null)} onDone={() => { setAction(null); onChanged(); }} />}
    </div>
  );
}

function AccrueForm({ agreement, title, onClose, onDone }: { agreement?: Detail; title: string; onClose: () => void; onDone: () => void }) {
  const defaultDate = () => {
    const end = lastMonthEnd();
    if (!agreement) return end;
    if (agreement.ended) return agreement.period_end;
    return end >= agreement.period_start ? end : todayIso();
  };
  const [date, setDate] = useState(defaultDate());
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        if (agreement) {
          await rpc('accounting', 'rebate_accrue', { p_id: agreement.id, p_as_of: date });
          toast.success('Accrual posted', { detail: 'The previous accrual was reversed on the same date.' });
        } else {
          const res = await rpc<{ done: number; failed: { reference: string; error: string }[] }>('accounting', 'rebate_accrue_all', { p_as_of: date });
          if (res.failed.length) toast.error(`${res.done} accrued, ${res.failed.length} failed`, { detail: res.failed.map((f) => `${f.reference}: ${f.error}`).join(' ') });
          else toast.success(`${res.done} ${res.done === 1 ? 'agreement' : 'agreements'} accrued`);
        }
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={title} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">Works out the qualifying volume to this date from posted {agreement ? (agreement.party_type === 'supplier' ? 'bills' : 'invoices') : 'bills and invoices'}, projects the period-end tier, reverses the last accrual and posts the new one. This also runs by itself on the 1st of each month.</p>
        <label>Accrue to<input type="date" required value={date} max={todayIso()} onChange={(e) => setDate(e.target.value)} /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Post accrual</button></div>
      </form>
    </Modal>
  );
}

function ClaimForm({ agreement, data, onClose, onDone }: { agreement: Detail; data: Data; onClose: () => void; onDone: () => void }) {
  const cur = data.currency;
  const earned = agreement.final?.actual.amount ?? 0;
  const [form, setForm] = useState({
    date: todayIso(), amount: String(earned), method: agreement.settlement as Method,
    document_id: agreement.open_documents[0]?.id || '', cash_account_id: data.cash_accounts[0]?.id || '', note: ''
  });
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: string) => setForm((now) => ({ ...now, [k]: v }));
  const supplier = agreement.party_type === 'supplier';
  const docWord = supplier ? 'bill' : 'invoice';
  const openTotal = agreement.open_documents.reduce((t, x) => t + Number(x.balance) * Number(x.rate), 0);
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'rebate_claim', { p_id: agreement.id, p: { ...form, document_id: form.method === 'credit' ? form.document_id : null, cash_account_id: form.method === 'cash' ? form.cash_account_id : null } });
        toast.success('Rebate claimed', { detail: 'The accrual was reversed, so the books now show the claimed amount.' });
        onDone();
      } catch (err: any) { setError(err.message); }
    });
  };
  return (
    <Modal title={`Claim ${agreement.reference}`} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <p className="muted">
          {agreement.final ? <>Final {supplier ? 'purchases' : 'sales'}: {volumeText(agreement, Number(agreement.final.actual.basis_volume), cur)}, tier {agreement.final.actual.tier || 'none'}. Earned: <strong>{money(earned, cur)}</strong>. </> : null}
          {supplier ? 'A vendor credit reduces what you owe the supplier.' : 'A credit note reduces what the customer owes, including any tax on it.'} The live accrual of {money(agreement.accrued, cur)} is then reversed.
        </p>
        <div className="form-grid">
          <label>Amount ({cur})<input type="number" required min="0.01" step="0.01" value={form.amount} onChange={(e) => set('amount', e.target.value)} />
            <span className="muted small">Change it if the {supplier ? 'supplier' : 'customer'} agreed a different figure.</span></label>
          <label>Claim date<input type="date" required min={agreement.period_end} max={todayIso()} value={form.date} onChange={(e) => set('date', e.target.value)} /></label>
        </div>
        <label>Settle by
          <select value={form.method} onChange={(e) => set('method', e.target.value)}>
            <option value="credit">{supplier ? 'Vendor credit on one bill' : 'Credit note on one invoice'}</option>
            <option value="offset">Offset against all open {docWord}s, oldest first</option>
            <option value="cash">{supplier ? 'Cash received' : 'Cash paid'}</option>
          </select>
        </label>
        {form.method === 'credit' && (
          <label>{supplier ? 'Bill' : 'Invoice'}
            <select required value={form.document_id} onChange={(e) => set('document_id', e.target.value)}>
              <option value="">Choose an open {docWord}</option>
              {agreement.open_documents.map((x) => <option key={x.id} value={x.id}>{x.number}, {day(x.date)}, {money(x.balance, x.currency)} open</option>)}
            </select>
            {agreement.open_documents.length === 0 && <span className="muted small">No open {docWord}s. Settle in cash instead.</span>}
          </label>
        )}
        {form.method === 'offset' && <p className="muted small">{agreement.open_documents.length} open {docWord}s, {money(openTotal, cur)} in total.</p>}
        {form.method === 'cash' && (
          <label>Bank or cash account
            <select required value={form.cash_account_id} onChange={(e) => set('cash_account_id', e.target.value)}>
              <option value="">Choose an account</option>
              {data.cash_accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
            </select>
          </label>
        )}
        <label>Note<textarea maxLength={1000} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Agreed with the account manager by email" /></label>
        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>Claim rebate</button></div>
      </form>
    </Modal>
  );
}

function AgreementForm({ agreement, data, onClose, onSaved }: { agreement: Agreement | null; data: Data; onClose: () => void; onSaved: (id: string) => void }) {
  const year = new Date().getFullYear();
  const me = data.people.find((p) => p.is_me);
  const [form, setForm] = useState({
    name: agreement?.name || '', party_type: agreement?.party_type || 'supplier' as Party, party_id: agreement?.party_id || '',
    period_start: agreement?.period_start || `${year}-01-01`, period_end: agreement?.period_end || `${year}-12-31`,
    basis: agreement?.basis || 'value', scope: agreement?.scope || 'all',
    item_ids: agreement?.item_ids || [] as string[], category_ids: agreement?.category_ids || [] as string[],
    tier_mode: agreement?.tier_mode || 'retrospective', rate_type: agreement?.rate_type || 'pct',
    accrual_method: agreement?.accrual_method || 'projected', settlement: agreement?.settlement || 'credit' as Method,
    auto_accrue: agreement ? agreement.auto_accrue : true, owner_id: agreement ? agreement.owner_id || '' : me?.id || '',
    note: agreement?.note || '', status: 'active'
  });
  const [tiers, setTiers] = useState<{ threshold: string; rate: string }[]>(
    agreement?.tiers.length ? agreement.tiers.map((t) => ({ threshold: String(Number(t.threshold)), rate: String(Number(t.rate)) })) : [{ threshold: '', rate: '' }]
  );
  const [itemQ, setItemQ] = useState('');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof form, v: any) => setForm((now) => ({ ...now, [k]: v }));
  const parties = form.party_type === 'supplier' ? data.vendors : data.customers;
  const toggle = (k: 'item_ids' | 'category_ids', id: string) =>
    setForm((now) => ({ ...now, [k]: now[k].includes(id) ? now[k].filter((x) => x !== id) : [...now[k], id] }));
  const items = data.items.filter((i) => form.item_ids.includes(i.id) || hasText(itemQ, i.name, i.sku)).slice(0, 60);
  const unit = form.basis === 'value' ? data.currency : 'units';

  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const id = await rpc<string>('accounting', 'rebate_save', {
          p_id: agreement?.id || null,
          p: { ...form, owner_id: form.owner_id || null, tiers: tiers.filter((t) => t.threshold !== '' || t.rate !== '') }
        });
        toast.success(agreement ? 'Saved' : 'Agreement added', { detail: agreement ? 'The next accrual uses the new terms.' : 'Progress shows from your posted documents straight away.' });
        onSaved(id);
      } catch (err: any) { setError(err.message); }
    });
  };

  return (
    <Modal title={agreement ? `Edit ${agreement.reference}` : 'New rebate agreement'} onClose={onClose}>
      <form onSubmit={submit} className={g.fields}>
        <label>Name<input required maxLength={160} value={form.name} onChange={(e) => set('name', e.target.value)} placeholder="Annual volume rebate 2026" /></label>
        <div className="form-grid">
          <label>Rebate with
            <select value={form.party_type} disabled={!!agreement?.has_postings} onChange={(e) => setForm((now) => ({ ...now, party_type: e.target.value as Party, party_id: '' }))}>
              <option value="supplier">A supplier (we earn it)</option>
              <option value="customer">A customer (we give it)</option>
            </select>
          </label>
          <label>{form.party_type === 'supplier' ? 'Supplier' : 'Customer'}
            <select required value={form.party_id} disabled={!!agreement?.has_postings} onChange={(e) => set('party_id', e.target.value)}>
              <option value="">Choose one</option>
              {parties.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}
            </select>
          </label>
          <label>From<input type="date" required value={form.period_start} onChange={(e) => set('period_start', e.target.value)} /></label>
          <label>To<input type="date" required min={form.period_start} value={form.period_end} onChange={(e) => set('period_end', e.target.value)} /></label>
        </div>

        <div className="form-grid">
          <label>Measured on
            <select value={form.basis} onChange={(e) => set('basis', e.target.value)}>
              <option value="value">{form.party_type === 'supplier' ? 'Purchase value' : 'Sales value'}, before tax</option>
              <option value="quantity">Quantity</option>
            </select>
          </label>
          <label>What counts
            <select value={form.scope} onChange={(e) => set('scope', e.target.value)}>
              <option value="all">Every line</option>
              <option value="items">Chosen items</option>
              <option value="categories">Chosen categories</option>
            </select>
          </label>
        </div>
        {form.scope === 'items' && (
          <fieldset>
            <legend>Items ({form.item_ids.length} chosen)</legend>
            <input type="search" aria-label="Search items" placeholder="Search items" value={itemQ} onChange={(e) => setItemQ(e.target.value)} />
            <div className={g.checks}>
              {items.map((i) => <label key={i.id}><input type="checkbox" checked={form.item_ids.includes(i.id)} onChange={() => toggle('item_ids', i.id)} /><span>{i.name}{i.sku ? ` (${i.sku})` : ''}</span></label>)}
            </div>
            {data.items.length === 0 && <span className="muted small">No stock items yet.</span>}
          </fieldset>
        )}
        {form.scope === 'categories' && (
          <fieldset>
            <legend>Categories</legend>
            <div className={g.checks}>
              {data.categories.map((c) => <label key={c.id}><input type="checkbox" checked={form.category_ids.includes(c.id)} onChange={() => toggle('category_ids', c.id)} /><span>{c.name}</span></label>)}
            </div>
            {data.categories.length === 0 && <span className="muted small">No item categories yet.</span>}
          </fieldset>
        )}

        <div className="form-grid">
          <label>Rebate is
            <select value={form.rate_type} onChange={(e) => set('rate_type', e.target.value)}>
              <option value="pct">A percentage of value</option>
              <option value="per_unit">A fixed amount per unit</option>
            </select>
          </label>
          <label>Tiers apply
            <select value={form.tier_mode} onChange={(e) => set('tier_mode', e.target.value)}>
              <option value="retrospective">Retrospective: top tier on all volume</option>
              <option value="incremental">Incremental: each rate on its band only</option>
            </select>
          </label>
        </div>
        <fieldset>
          <legend>Tiers</legend>
          {tiers.map((t, i) => (
            <div key={i} className="form-grid">
              <label>From ({unit})<input type="number" min="0" step="any" required value={t.threshold} onChange={(e) => setTiers((now) => now.map((x, j) => (j === i ? { ...x, threshold: e.target.value } : x)))} placeholder={i === 0 ? '10000' : ''} /></label>
              <label>{form.rate_type === 'pct' ? 'Rebate %' : `Per unit (${data.currency})`}<input type="number" min="0" step="any" required value={t.rate} onChange={(e) => setTiers((now) => now.map((x, j) => (j === i ? { ...x, rate: e.target.value } : x)))} placeholder={form.rate_type === 'pct' ? '2' : '0.50'} /></label>
              {tiers.length > 1 && <div><button type="button" className="small" onClick={() => setTiers((now) => now.filter((_, j) => j !== i))}>Remove</button></div>}
            </div>
          ))}
          {tiers.length < 12 && <div><button type="button" className="small" onClick={() => setTiers((now) => [...now, { threshold: '', rate: '' }])}>Add tier</button></div>}
        </fieldset>

        <div className="form-grid">
          <label>Accrue
            <select value={form.accrual_method} onChange={(e) => set('accrual_method', e.target.value)}>
              <option value="projected">At the projected period-end tier</option>
              <option value="achieved">Only at the tier reached so far</option>
            </select>
          </label>
          <label>Settles by
            <select value={form.settlement} onChange={(e) => set('settlement', e.target.value)}>
              <option value="credit">{form.party_type === 'supplier' ? 'Vendor credit' : 'Credit note'}</option>
              <option value="offset">Offset against open {form.party_type === 'supplier' ? 'bills' : 'invoices'}</option>
              <option value="cash">Cash</option>
            </select>
          </label>
          <PersonSelect people={data.people} value={form.owner_id} onChange={(v) => set('owner_id', v)} />
          {!agreement && (
            <label>Start
              <select value={form.status} onChange={(e) => set('status', e.target.value)}>
                <option value="active">Now</option>
                <option value="draft">Save as a draft</option>
              </select>
            </label>
          )}
        </div>
        <label className="check"><input type="checkbox" checked={form.auto_accrue} onChange={(e) => set('auto_accrue', e.target.checked)} /> Accrue automatically on the 1st of each month</label>
        <label>Note<textarea maxLength={2000} value={form.note} onChange={(e) => set('note', e.target.value)} placeholder="Paid quarterly in arrears by credit note, per the 2026 trading terms" /></label>

        {error && <ErrorNotice message={error} />}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy}>{agreement ? 'Save' : 'Add agreement'}</button></div>
      </form>
    </Modal>
  );
}
