import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import ErrorNotice from '@/components/ErrorNotice';
import ShopNav, { Attention, amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import NewPrescription from '@/components/NewPrescription';
import s from '@/styles/shop.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function ShopPharmacy() {
  return <AppShell><PharmacyApp /></AppShell>;
}

type Tab = 'rx' | 'cd' | 'drugs' | 'access';
const KIND: Record<string, string> = {
  opening: 'Opening balance', received: 'Received', sold: 'Sold', returned: 'Returned by patient', destroyed: 'Destroyed', adjusted: 'Correction'
};
const RX_STATUS: Record<string, [string, string]> = { open: ['pending', 'Open'], dispensed: ['paid', 'Dispensed'], cancelled: ['cancelled', 'Cancelled'] };
const when = (v?: string) => (v ? new Date(v).toLocaleString() : '');

function PharmacyApp() {
  const account = useAccount();
  const [tab, setTab] = useState<Tab>('rx');
  const [catalog, setCatalog] = useState<any>(null);
  const [error, setError] = useState('');

  const loadCatalog = useCallback(async () => {
    try { setCatalog(await rpc('commerce', 'pharmacy_catalog')); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { loadCatalog(); }, [loadCatalog]);

  const level: string | null = catalog?.level ?? null;
  const head = (
    <div className="page-head">
      <div>
        <h1>Pharmacy</h1>
        <p className="muted">Prescriptions linked to the customer and the sale, the controlled-drug register with its running balance, and generic substitutes at the register.</p>
      </div>
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Pharmacy didn’t load" message={error} onRetry={loadCatalog} /></div>;
  if (!catalog) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={5} columns={4} /></div>;

  const tabs: [Tab, string][] = [['rx', 'Prescriptions'], ['cd', 'Controlled drugs'], ['drugs', 'Medicines'], ...(level === 'manage' ? [['access', 'Access and log'] as [Tab, string]] : [])];
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <div className="tabs" role="tablist" aria-label="Pharmacy">
        {tabs.map(([key, label]) => <button key={key} type="button" role="tab" aria-selected={tab === key} className={`always ${tab === key ? 'active' : ''}`} onClick={() => setTab(key)}>{label}</button>)}
      </div>
      {(tab === 'rx' || tab === 'cd') && !level ? (
        <div className="card"><EmptyState icon="inbox" title="Pharmacy records are private" line="Prescriptions and the controlled-drug register can only be opened by owners, admins and staff they give pharmacy access to." /></div>
      ) : tab === 'rx' ? <Prescriptions level={level!} drugs={catalog.drugs} />
        : tab === 'cd' ? <Register level={level!} />
        : tab === 'drugs' ? <Medicines catalog={catalog} canManage={!!account?.isManager} onSaved={loadCatalog} />
        : <Access />}
    </div>
  );
}

// ---------------------------------------------------------------- prescriptions
function Prescriptions({ level, drugs }: { level: string; drugs: any[] }) {
  const [list, setList] = useState<any[] | null>(null);
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [open, setOpen] = useState<any>(null);
  const load = useCallback(async (q?: string) => {
    try { setList(await rpc('commerce', 'pharmacy_prescriptions', { p_customer: null, p_search: q || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  useEffect(() => { const t = setTimeout(() => { if (list) load(search); }, 300); return () => clearTimeout(t); /* eslint-disable-next-line react-hooks/exhaustive-deps */ }, [search]);

  return (
    <section className="card">
      <div className={s.title}>
        <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Customer, phone, prescriber or number" aria-label="Find a prescription" style={{ maxWidth: 320 }} />
        {level !== 'read' && <button type="button" className="primary" onClick={() => setAdding(true)}>New prescription</button>}
      </div>
      {error ? <p className="error">{error}</p> : !list ? <SkeletonTable rows={4} columns={5} /> : list.length === 0 ? (
        <EmptyState compact icon="inbox" title="No prescriptions yet" line="Add the prescription when the customer hands it in. At the register, pick it when you sell the medicine and the sale is linked to it." />
      ) : (
        <div className={`table-wrap ${s.hide3} ${s.hide4} ${s.hide5}`}><table>
          <thead><tr><th>#</th><th>Customer</th><th>Prescriber</th><th>Medicines</th><th>Issued</th><th>Status</th></tr></thead>
          <tbody>{list.map((r) => (
            <tr key={r.id} onClick={() => setOpen(r)} style={{ cursor: 'pointer' }}>
              <td>{r.number}</td><td>{r.customer}</td><td>{r.prescriber}</td>
              <td>{r.items.map((i: any) => `${i.drug} (${i.dispensed}/${i.allowed})`).join(', ')}</td>
              <td>{r.issued_on}{r.expired ? <span className="badge overdue" style={{ marginLeft: 6 }}>Expired</span> : null}</td>
              <td><span className={`badge ${RX_STATUS[r.status]?.[0]}`}>{RX_STATUS[r.status]?.[1]}</span></td>
            </tr>
          ))}</tbody>
        </table></div>
      )}
      {adding && <NewPrescription drugs={drugs} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(search); }} />}
      {open && <PrescriptionView rx={open} canWrite={level !== 'read'} onClose={() => setOpen(null)} onChanged={() => { setOpen(null); load(search); }} />}
    </section>
  );
}

function PrescriptionView({ rx, canWrite, onClose, onChanged }: { rx: any; canWrite: boolean; onClose: () => void; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const cancel = () => run(async () => {
    const reason = window.prompt('Why is this prescription being cancelled?', '');
    if (reason === null) return;
    try { await rpc('commerce', 'pharmacy_cancel_prescription', { p_rx: rx.id, p_reason: reason }); toast.success('Prescription cancelled'); onChanged(); } catch (err: any) { toast.error('Not cancelled', { detail: err.message }); }
  });
  return (
    <Modal title={`Prescription #${rx.number}`} onClose={onClose}>
      <p><strong>{rx.customer}</strong>{rx.customer_phone ? ` · ${rx.customer_phone}` : ''}</p>
      <p className="muted">From {rx.prescriber}{rx.prescriber_reg ? ` (${rx.prescriber_reg})` : ''}, issued {rx.issued_on}{rx.expires_on ? `, valid until ${rx.expires_on}` : ''}</p>
      <div className="table-wrap"><table>
        <thead><tr><th>Medicine</th><th>Dose</th><th>Allowed</th><th>Given</th></tr></thead>
        <tbody>{rx.items.map((i: any) => <tr key={i.id}><td>{i.drug}</td><td>{i.dose}</td><td>{i.quantity}{i.repeats ? ` + ${i.repeats} repeat${i.repeats > 1 ? 's' : ''}` : ''}</td><td>{i.dispensed} of {i.allowed}</td></tr>)}</tbody>
      </table></div>
      <h4>Sales</h4>
      {rx.sales.length === 0 ? <p className="muted">Not dispensed yet.</p> : <ul>{rx.sales.map((x: any) => <li key={x.order_id}>Sale #{x.number}, {when(x.at)}{x.by ? `, by ${x.by}` : ''}</li>)}</ul>}
      {rx.note && <p className="muted small" style={{ whiteSpace: 'pre-wrap' }}>{rx.note}</p>}
      <div className="form-actions">
        {canWrite && rx.status === 'open' && <button type="button" disabled={busy} onClick={cancel}>Cancel prescription</button>}
        <button type="button" className="primary always" onClick={onClose}>Close</button>
      </div>
    </Modal>
  );
}

// ---------------------------------------------------------------- controlled-drug register
function Register({ level }: { level: string }) {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const [drug, setDrug] = useState<string>('');
  const [entry, setEntry] = useState<any>(null);
  const [check, setCheck] = useState<any>(null);
  const [fixing, setFixing] = useState<any>(null);
  const load = useCallback(async () => {
    try { setData(await rpc('commerce', 'cd_overview', { p_item: null })); setError(''); } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);
  if (error) return <div className="card"><p className="error">{error}</p></div>;
  if (!data) return <SkeletonTable rows={5} columns={6} />;
  const entries = drug ? data.entries.filter((e: any) => e.item_id === drug) : data.entries;
  return (
    <>
      <section className="card">
        <h3 className={s.title}>Controlled drugs <span className="muted small">Mark a medicine as controlled under Medicines to start its register.</span></h3>
        {data.drugs.length === 0 ? <EmptyState compact icon="inventory" title="No controlled drugs yet" line="Open Medicines, pick the item and tick “Controlled drug”. Its register starts at the stock you have now." /> : (
          <div className={`table-wrap ${s.hide2} ${s.hide5}`}><table>
            <thead><tr><th>Drug</th><th>Schedule</th><th className="num">Register balance</th><th className="num">Stock in Inventory</th><th>Last check</th><th /></tr></thead>
            <tbody>{data.drugs.map((d: any) => (
              <tr key={d.item_id}>
                <td>{d.name}{d.strength ? ` ${d.strength}` : ''}</td><td>{d.schedule || ''}</td>
                <td className="num"><strong>{d.balance}</strong></td>
                <td className="num">{d.stock}{Number(d.stock) !== Number(d.balance) && <span className="badge overdue" style={{ marginLeft: 6 }}>Differs</span>}</td>
                <td>{d.last_check ? `${when(d.last_check.at)} (counted ${d.last_check.counted})` : <span className="muted">Never</span>}</td>
                <td style={{ whiteSpace: 'nowrap' }}>
                  {level !== 'read' && <button type="button" className="small" onClick={() => setEntry(d)}>Record</button>}{' '}
                  {level === 'manage' && <button type="button" className="small" onClick={() => setCheck(d)}>Check stock</button>}
                </td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>

      <Attention clear="Every controlled-drug sale is in the register." items={[
        data.unrecorded.length > 0 && { label: `${data.unrecorded.length} controlled-drug ${data.unrecorded.length === 1 ? 'sale is' : 'sales are'} missing from the register`, tone: 'danger', cta: 'Record below' }
      ]} />
      {data.unrecorded.length > 0 && (
        <section className="card" role="alert">
          <h3 className={s.title}>Sales missing from the register</h3>
          <p className="muted small">These register sales had a controlled drug but no register line. Link the prescription to record them.</p>
          <div className={`table-wrap ${s.hide2} ${s.hide5}`}><table>
            <thead><tr><th>Sale</th><th>Customer</th><th>Drug</th><th className="num">Qty</th><th>When</th><th /></tr></thead>
            <tbody>{data.unrecorded.map((u: any) => (
              <tr key={`${u.order_id}${u.item}`}><td>#{u.number}</td><td>{u.customer}</td><td>{u.item}</td><td className="num">{u.quantity}</td><td>{when(u.at)}</td>
                <td>{level !== 'read' && <button type="button" className="small" onClick={() => setFixing(u)}>Record</button>}</td></tr>
            ))}</tbody>
          </table></div>
        </section>
      )}

      <section className="card">
        <div className={s.title}>
          <span>Register</span>
          <select value={drug} onChange={(e) => setDrug(e.target.value)} aria-label="Show one drug">
            <option value="">All drugs</option>
            {data.drugs.map((d: any) => <option key={d.item_id} value={d.item_id}>{d.name}</option>)}
          </select>
        </div>
        {entries.length === 0 ? <p className="muted">Nothing recorded yet.</p> : (
          <div className={`table-wrap ${s.hide4} ${s.hide6} ${s.hide7}`}><table>
            <thead><tr><th>When</th><th>Drug</th><th>What</th><th className="num">In / out</th><th className="num">Balance</th><th>Customer / prescription</th><th>Reference</th><th>By</th></tr></thead>
            <tbody>{entries.map((e: any) => (
              <tr key={e.id}>
                <td>{when(e.at)}</td><td>{e.name}</td><td>{KIND[e.kind]}</td>
                <td className="num">{e.quantity > 0 ? `+${e.quantity}` : e.quantity}</td><td className="num"><strong>{e.balance}</strong></td>
                <td>{e.customer || ''}{e.prescription_number ? ` · Rx #${e.prescription_number}` : ''}{e.prescriber ? ` · ${e.prescriber}` : ''}</td>
                <td>{e.reference || ''}{e.note ? ` · ${e.note}` : ''}{e.witness ? ` · witness ${e.witness}` : ''}</td>
                <td>{e.by}</td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
        <p className="muted small">Lines are never edited or deleted. A mistake is put right with a correction line, which only an owner or admin can add.</p>
      </section>

      {level === 'manage' && data.checks?.length > 0 && (
        <section className="card">
          <h3 className={s.title}>Stock checks</h3>
          <div className={`table-wrap ${s.hide6} ${s.hide7}`}><table>
            <thead><tr><th>When</th><th>Drug</th><th className="num">Register</th><th className="num">Counted</th><th className="num">Difference</th><th>Note</th><th>By</th></tr></thead>
            <tbody>{data.checks.map((c: any) => <tr key={c.id}><td>{when(c.at)}</td><td>{c.name}</td><td className="num">{c.register_balance}</td><td className="num">{c.counted}</td>
              <td className="num">{c.difference === 0 ? 'None' : <span className="error">{c.difference > 0 ? `+${c.difference}` : c.difference}</span>}</td><td>{c.note}</td><td>{c.by}</td></tr>)}</tbody>
          </table></div>
        </section>
      )}

      {entry && <RecordEntry drug={entry} manage={level === 'manage'} onClose={() => setEntry(null)} onSaved={() => { setEntry(null); load(); }} />}
      {check && <StockCheck drug={check} onClose={() => setCheck(null)} onSaved={() => { setCheck(null); load(); }} />}
      {fixing && <LinkSale sale={fixing} onClose={() => setFixing(null)} onSaved={() => { setFixing(null); load(); }} />}
    </>
  );
}

function RecordEntry({ drug, manage, onClose, onSaved }: { drug: any; manage: boolean; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ kind: 'received', quantity: '', reference: '', note: '', witness: '' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const r: any = await rpc('commerce', 'cd_record', { p_item: drug.item_id, p_kind: form.kind, p_quantity: Number(form.quantity), p_reference: form.reference || null, p_note: form.note || null, p_witness: form.witness || null });
        toast.success('Recorded', { detail: `Balance is now ${r.balance}` });
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Record ${drug.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Register balance now: <strong>{drug.balance}</strong>. Register sales are added by the register itself.</p>
        <div className="form-grid">
          <label>What happened
            <select value={form.kind} onChange={(e) => setForm({ ...form, kind: e.target.value })}>
              <option value="received">Received from supplier</option>
              <option value="returned">Returned by a patient</option>
              {manage && <option value="destroyed">Destroyed</option>}
              {manage && <option value="adjusted">Correction (+ or −)</option>}
            </select>
          </label>
          <label>Quantity<input type="number" required step={1} min={form.kind === 'adjusted' ? undefined : 1} value={form.quantity} onChange={(e) => setForm({ ...form, quantity: e.target.value })} /></label>
          <label style={{ gridColumn: '1 / -1' }}>{form.kind === 'received' ? 'Supplier and invoice or delivery note' : 'Reference'}<input maxLength={200} required={form.kind === 'received'} value={form.reference} onChange={(e) => setForm({ ...form, reference: e.target.value })} /></label>
          {form.kind === 'destroyed' && <label>Witness<input required maxLength={120} value={form.witness} onChange={(e) => setForm({ ...form, witness: e.target.value })} /></label>}
          <label style={{ gridColumn: '1 / -1' }}>{form.kind === 'adjusted' || form.kind === 'destroyed' ? 'Reason' : 'Note'}<input maxLength={500} required={form.kind === 'adjusted' || form.kind === 'destroyed'} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
        </div>
        <p className="muted small">This changes the register only. Receive the stock in Inventory as usual so both stay the same.</p>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Add to register</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function StockCheck({ drug, onClose, onSaved }: { drug: any; onClose: () => void; onSaved: () => void }) {
  const [counted, setCounted] = useState('');
  const [note, setNote] = useState('');
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    return run(async () => {
      try {
        const r: any = await rpc('commerce', 'cd_check', { p_item: drug.item_id, p_counted: Number(counted), p_note: note || null });
        if (r.difference === 0) toast.success('Count matches the register'); else toast.error(`Count is ${r.difference > 0 ? 'over' : 'short'} by ${Math.abs(r.difference)}`, { detail: 'Saved with your note. Add a correction line once you know why.' });
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={`Check ${drug.name}`} onClose={onClose}>
      <form onSubmit={submit}>
        <p className="muted">Count what is physically on the shelf without looking at the balance, then enter it.</p>
        <div className="form-grid">
          <label>Counted<input type="number" min={0} required autoFocus value={counted} onChange={(e) => setCounted(e.target.value)} /></label>
          <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={500} value={note} onChange={(e) => setNote(e.target.value)} placeholder="Needed if the count is different" /></label>
        </div>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save check</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function LinkSale({ sale, onClose, onSaved }: { sale: any; onClose: () => void; onSaved: () => void }) {
  const [list, setList] = useState<any[] | null>(null);
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { rpc<any[]>('commerce', 'pharmacy_prescriptions', { p_customer: null, p_search: sale.customer || null }).then(setList).catch((e) => setProblem(e.message)); }, [sale.customer]);
  const link = (rx: string | null) => run(async () => {
    try { await rpc('commerce', 'pharmacy_record_sale', { p_order: sale.order_id, p_prescription: rx }); toast.success(`Sale #${sale.number} is in the register`); onSaved(); } catch (err: any) { setProblem(err.message); }
  });
  return (
    <Modal title={`Record sale #${sale.number}`} onClose={onClose}>
      <p className="muted">{sale.quantity} × {sale.item} to {sale.customer}. Pick the prescription it was sold on.</p>
      {!list ? <p className="muted">Looking…</p> : list.length === 0 ? <p className="muted">No prescriptions found for {sale.customer}. Add one first.</p> : (
        <ul className={s.found}>{list.filter((r) => r.status !== 'cancelled').map((r) => <li key={r.id}><button type="button" disabled={busy} className="always" onClick={() => link(r.id)}><span>#{r.number} · {r.prescriber} · {r.issued_on}</span></button></li>)}</ul>
      )}
      {problem && <p className="error">{problem}</p>}
      <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button></div>
    </Modal>
  );
}

// ---------------------------------------------------------------- medicines (ingredient, strength, flags)
function Medicines({ catalog, canManage, onSaved }: { catalog: any; canManage: boolean; onSaved: () => void }) {
  const [items, setItems] = useState<any[] | null>(null);
  const [search, setSearch] = useState('');
  const [editing, setEditing] = useState<any>(null);
  useEffect(() => { rpc<any>('commerce', 'register_data').then((d) => setItems(d?.items || [])).catch(() => setItems([])); }, []);
  const byItem = useMemo(() => new Map<string, any>((catalog.drugs || []).map((d: any) => [d.item_id, d])), [catalog]);
  const rows = (items || []).filter((i) => !search.trim() || `${i.name} ${i.sku || ''} ${byItem.get(i.id)?.ingredient || ''}`.toLowerCase().includes(search.trim().toLowerCase())).slice(0, 200);
  return (
    <section className="card">
      <div className={s.title}>
        <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Find an item or ingredient" aria-label="Find a medicine" style={{ maxWidth: 320 }} />
        <span className="muted small">Items with the same ingredient, strength and form are offered as substitutes at the register.</span>
      </div>
      {!items ? <SkeletonTable rows={5} columns={5} /> : (
        <div className={`table-wrap ${s.hide2} ${s.hide3} ${s.hide5}`}><table>
          <thead><tr><th>Item</th><th>Active ingredient</th><th>Strength / form</th><th className="num">Price</th><th>Flags</th><th /></tr></thead>
          <tbody>{rows.map((i) => {
            const d = byItem.get(i.id);
            return (
              <tr key={i.id}>
                <td>{i.name}</td><td>{d?.ingredient || <span className="muted">Not set</span>}</td><td>{[d?.strength, d?.form].filter(Boolean).join(' ')}</td>
                <td className="num">{amount(i.price, catalog.currency)}</td>
                <td>{d?.is_generic && <span className="badge">Generic</span>} {d?.needs_rx && <span className="badge pending">Prescription</span>} {d?.controlled && <span className="badge overdue">Controlled{d.schedule ? ` ${d.schedule}` : ''}</span>}</td>
                <td>{canManage && <button type="button" className="small" onClick={() => setEditing({ item: i, drug: d })}>Edit</button>}</td>
              </tr>
            );
          })}</tbody>
        </table></div>
      )}
      {editing && <DrugForm item={editing.item} drug={editing.drug} onClose={() => setEditing(null)} onSaved={() => { setEditing(null); onSaved(); }} />}
    </section>
  );
}

function DrugForm({ item, drug, onClose, onSaved }: { item: any; drug: any; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ ingredient: drug?.ingredient || '', strength: drug?.strength || '', form: drug?.form || '', schedule: drug?.schedule || '',
    is_generic: !!drug?.is_generic, needs_rx: !!drug?.needs_rx, controlled: !!drug?.controlled });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (form.controlled && !drug?.controlled && !(await confirmDialog(`Start a controlled-drug register for ${item.name}? It opens at the ${item.quantity} in stock now, and its lines can never be deleted.`))) return undefined;
    return run(async () => {
      try { await rpc('commerce', 'pharmacy_save_drug', { p_item: item.id, p_data: form }); toast.success('Saved'); onSaved(); } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title={item.name} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Active ingredient<input maxLength={200} value={form.ingredient} onChange={(e) => setForm({ ...form, ingredient: e.target.value })} placeholder="Paracetamol" /></label>
          <label>Strength<input maxLength={60} value={form.strength} onChange={(e) => setForm({ ...form, strength: e.target.value })} placeholder="500 mg" /></label>
          <label>Form<input maxLength={60} value={form.form} onChange={(e) => setForm({ ...form, form: e.target.value })} placeholder="tablet" /></label>
          <label>Schedule<input maxLength={40} value={form.schedule} onChange={(e) => setForm({ ...form, schedule: e.target.value })} placeholder="Only for controlled drugs" /></label>
        </div>
        <label className={s.inlineCheck}><input type="checkbox" checked={form.is_generic} onChange={(e) => setForm({ ...form, is_generic: e.target.checked })} /> Generic</label>
        <label className={s.inlineCheck}><input type="checkbox" checked={form.needs_rx || form.controlled} disabled={form.controlled} onChange={(e) => setForm({ ...form, needs_rx: e.target.checked })} /> Needs a prescription</label>
        <label className={s.inlineCheck}><input type="checkbox" checked={form.controlled} onChange={(e) => setForm({ ...form, controlled: e.target.checked })} /> Controlled drug (keeps a register)</label>
        {problem && <p className="error">{problem}</p>}
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

// ---------------------------------------------------------------- access
function Access() {
  const [data, setData] = useState<any>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const load = useCallback(async () => { try { setData(await rpc('commerce', 'pharmacy_access')); } catch (err: any) { setError(err.message); } }, []);
  useEffect(() => { load(); }, [load]);
  const grant = (m: any, on: boolean, write: boolean) => run(async () => {
    try { await rpc('commerce', 'pharmacy_grant', { p_user: m.user_id, p_on: on, p_can_write: write }); await load(); } catch (err: any) { toast.error('Not changed', { detail: err.message }); }
  });
  if (error) return <div className="card"><p className="error">{error}</p></div>;
  if (!data) return <SkeletonTable rows={4} columns={3} />;
  return (
    <>
      <section className="card">
        <h3 className={s.title}>Who can see pharmacy records</h3>
        <div className="table-wrap"><table>
          <thead><tr><th>Person</th><th>Role</th><th>Access</th></tr></thead>
          <tbody>{data.members.map((m: any) => (
            <tr key={m.user_id}><td>{m.name}<div className="muted small">{m.email}</div></td><td>{m.role}</td>
              <td>{m.role === 'owner' || m.role === 'admin' ? <span className="muted">Always (owner or admin)</span> : (
                <select value={!m.granted ? 'none' : m.can_write ? 'write' : 'read'} disabled={busy} onChange={(e) => grant(m, e.target.value !== 'none', e.target.value === 'write')} aria-label={`Pharmacy access for ${m.name}`}>
                  <option value="none">No access</option><option value="read">Read only</option><option value="write">Read and dispense</option>
                </select>
              )}</td></tr>
          ))}</tbody>
        </table></div>
      </section>
      <section className="card">
        <h3 className={s.title}>Access log <span className="muted small">Every time someone opens prescriptions or the register</span></h3>
        {data.log.length === 0 ? <p className="muted">Nothing yet.</p> : (
          <div className={`table-wrap ${s.hide4}`}><table>
            <thead><tr><th>When</th><th>Who</th><th>What</th><th>Detail</th></tr></thead>
            <tbody>{data.log.map((l: any, i: number) => <tr key={i}><td>{when(l.at)}</td><td>{l.who}</td><td>{l.action}</td><td>{l.prescription ? `Rx #${l.prescription} ` : ''}{l.detail || ''}</td></tr>)}</tbody>
          </table></div>
        )}
      </section>
    </>
  );
}
