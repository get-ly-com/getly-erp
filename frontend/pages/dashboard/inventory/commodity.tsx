import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import Segmented from '@/components/ui/Segmented';
import Stat from '@/components/ui/Stat';
import styles from '@/styles/inventory.module.css';
import Modal from '@/components/Modal';
import { inv, useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, money, today } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function Commodity() {
  return <AppShell><CommodityApp /></AppShell>;
}

const PLEDGE: Record<string, string> = { free: 'Free', pledged: 'Pledged', released: 'Released' };

function CommodityApp() {
  const { data, error, reload } = useRpc<any>('inventory', 'commodity_overview');
  const [table, setTable] = useState<any>(null);
  const [issuing, setIssuing] = useState(false);
  const [pledging, setPledging] = useState<any>(null);

  const [working, setWorking] = useState('');
  const [search, setSearch] = useState('');
  const [show, setShow] = useState<'store' | 'pledged' | 'delivered' | 'all'>('store');
  const receipts: any[] = data?.receipts || [];
  const inStore = receipts.filter((w) => w.status === 'issued');
  const pledged = inStore.filter((w) => w.pledge_status === 'pledged');
  const q = search.trim().toLowerCase();
  const shown = receipts.filter((w) => (show === 'all' || (show === 'store' ? w.status === 'issued' : show === 'pledged' ? w.status === 'issued' && w.pledge_status === 'pledged' : w.status === 'delivered'))
    && (!q || `wr-${w.number} ${w.lot_ref} ${w.item} ${w.depositor || ''} ${w.pledgee || ''}`.toLowerCase().includes(q)));
  const netInStore = inStore.reduce((n, w) => n + Number(w.net_kg || 0), 0);
  const noTable = (data?.tables || []).length === 0;

  const act = async (id: string, action: string, done: string, ask?: string) => {
    if (ask && !(await confirmDialog(ask))) return;
    setWorking(id);
    try {
      await inv('warehouse_receipt_action', { p_id: id, p_action: action });
      toast.success(done);
      reload();
    } catch (err: any) {
      toast.error('That didn’t save', { detail: err.message });
    } finally {
      setWorking('');
    }
  };

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Warehouse receipts" line="Weigh each lot in, adjust weight and price for moisture and grade from your table, and issue a receipt that can be pledged to a bank.">
        <button type="button" className="primary" disabled={!data} onClick={() => setIssuing(true)}>Issue a receipt</button>
        <button type="button" onClick={() => setTable({})}>New quality table</button>
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load warehouse receipts" message={error} onRetry={reload} />
      <p className="sr-only" role="status" aria-live="polite">{data ? `${shown.length} ${shown.length === 1 ? 'receipt' : 'receipts'} shown` : 'Loading receipts'}</p>
      {!data ? <SkeletonTable rows={4} columns={6} /> : (
        <>
          <Attention clear="Nothing pledged and a quality table is set up." points={[
            pledged.length > 0 && { label: `${pledged.length} ${pledged.length === 1 ? 'receipt is' : 'receipts are'} pledged to a bank, ${money(pledged.reduce((n, w) => n + Number(w.pledge_amount || 0), 0))} in all. Release before delivering out.`, action: 'Show', onClick: () => setShow('pledged') },
            noTable && { label: 'No quality table yet, so receipts are issued without moisture or grade adjustments', action: 'New table', onClick: () => setTable({}) }
          ]} />
          <div className={styles.statRow}>
            <Stat label="Net weight in store" value={`${netInStore.toLocaleString()} kg`} note={`${inStore.length} ${inStore.length === 1 ? 'receipt' : 'receipts'}`} />
            <Stat label="Pledged" value={pledged.length} tone={pledged.length ? 'warn' : undefined} note={money(pledged.reduce((n, w) => n + Number(w.pledge_amount || 0), 0))} />
            <Stat label="Delivered out" value={receipts.filter((w) => w.status === 'delivered').length} />
          </div>
          <section className="card">
            <h2 style={{ marginTop: 0 }}>Quality tables</h2>
            {data.tables.length === 0 ? <EmptyState compact icon="inventory" title="No quality tables yet" line="A table says how much weight and price to take off for each moisture band and grade." action={{ label: 'New quality table', onClick: () => setTable({}) }} /> : (
              <div className="table-wrap"><table>
                <thead><tr><th>Table</th><th className={styles.hideSm}>Base moisture</th><th className={styles.hideSm}>Moisture bands</th><th className={styles.hideMd}>Grades</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>{data.tables.map((t: any) => (
                  <tr key={t.id}><td>{t.name}</td><td className={styles.hideSm}>{Number(t.base_moisture)}%</td>
                    <td className={`wrap small ${styles.hideSm}`}>{t.moisture_bands.map((b: any) => `${b.from}–${b.to}%: −${b.weight_pct || 0}% kg${Number(b.price_pct) ? `, ${b.price_pct}% price` : ''}`).join('; ') || 'None'}</td>
                    <td className={`wrap small ${styles.hideMd}`}>{t.grades.map((g: any) => `${g.grade}: ${Number(g.weight_pct) ? `−${g.weight_pct}% kg, ` : ''}${g.price_pct || 0}% price`).join('; ') || 'None'}</td>
                    <td><button type="button" className="small" aria-label={`Edit table ${t.name}`} onClick={() => setTable(t)}>Edit</button></td></tr>
                ))}</tbody>
              </table></div>
            )}
          </section>

          {data.receipts.length === 0 ? (
            <EmptyState icon="inventory" title="No warehouse receipts yet" line="Issue one when a lot is weighed into store." action={{ label: 'Issue a receipt', onClick: () => setIssuing(true) }} />
          ) : (
            <>
            <div className={styles.toolbar}>
              <SearchBox value={search} onChange={setSearch} label="Search receipts" placeholder="Receipt, lot, commodity, depositor or bank" />
              <Segmented label="Show" value={show} onChange={setShow} options={[
                { value: 'store', label: `In store ${inStore.length}` },
                { value: 'pledged', label: `Pledged ${pledged.length}` },
                { value: 'delivered', label: `Delivered ${receipts.filter((w) => w.status === 'delivered').length}` },
                { value: 'all', label: `All ${receipts.length}` }
              ]} />
            </div>
            {shown.length === 0 ? (
              <div className="card"><EmptyState compact icon="search" title="No receipts match" line="Try another word or filter." action={{ label: 'Clear filters', onClick: () => { setSearch(''); setShow('all'); } }} /></div>
            ) : (
            <div className="card table-wrap"><table>
              <thead><tr><th>Receipt</th><th className={styles.hideSm}>Lot</th><th className={styles.hideMd}>Depositor</th><th className={`num ${styles.hideMd}`}>Gross kg</th><th className={styles.hideMd}>Moisture / grade</th><th className="num">Net kg</th><th className={`num ${styles.hideSm}`}>Price</th><th>Pledge</th><th className={styles.hideSm}>Status</th><th><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>{shown.map((w: any) => (
                <tr key={w.id}>
                  <td>WR-{w.number}<span className="muted small" style={{ display: 'block' }}>{formatDate(w.issued_on)}</span></td>
                  <td className={styles.hideSm}>{w.lot_ref}<span className="muted small" style={{ display: 'block' }}>{w.item}{w.location ? ` · ${w.location}` : ''}</span></td>
                  <td className={styles.hideMd}>{w.depositor || <span className="muted">Own stock</span>}</td>
                  <td className={`num ${styles.hideMd}`}>{Number(w.gross_kg).toLocaleString()}</td>
                  <td className={styles.hideMd}>{w.moisture_pct != null ? `${Number(w.moisture_pct)}%` : '–'}{w.grade ? ` · ${w.grade}` : ''}{Number(w.weight_deduct_pct) ? <span className="muted small" style={{ display: 'block' }}>−{Number(w.weight_deduct_pct)}% kg</span> : null}</td>
                  <td className="num"><b>{Number(w.net_kg).toLocaleString()}</b></td>
                  <td className={`num ${styles.hideSm}`}>{w.adjusted_price != null ? money(w.adjusted_price) : '–'}{Number(w.price_adjust_pct) ? <span className="muted small" style={{ display: 'block' }}>{Number(w.price_adjust_pct) > 0 ? '+' : ''}{Number(w.price_adjust_pct)}% of {money(w.base_price)}</span> : null}</td>
                  <td><span className={`badge ${w.pledge_status === 'pledged' ? 'warn' : ''}`}>{PLEDGE[w.pledge_status]}</span>
                    {w.pledgee && <span className="muted small" style={{ display: 'block' }}>{w.pledgee}{w.pledge_amount ? ` · ${money(w.pledge_amount)}` : ''}</span>}</td>
                  <td className={styles.hideSm}>{w.status === 'issued' ? 'In store' : w.status === 'delivered' ? 'Delivered' : 'Cancelled'}</td>
                  <td className="wrap"><div style={{ display: 'flex', gap: 6, flexWrap: 'wrap' }}>
                    {w.status === 'issued' && w.pledge_status !== 'pledged' && <button type="button" className="small" aria-label={`Pledge WR-${w.number}`} onClick={() => setPledging(w)}>Pledge</button>}
                    {w.status === 'issued' && w.pledge_status === 'pledged' && <button type="button" className="small" disabled={working === w.id} aria-label={`Release pledge on WR-${w.number}`} onClick={() => act(w.id, 'release', 'Pledge released', `Release the pledge on WR-${w.number}${w.pledgee ? ` to ${w.pledgee}` : ''}? Do this only once the bank has agreed.`)}>{working === w.id ? 'Saving…' : 'Release pledge'}</button>}
                    {w.status === 'issued' && w.pledge_status !== 'pledged' && <button type="button" className="small" disabled={working === w.id} aria-label={`Mark WR-${w.number} delivered`} onClick={() => act(w.id, 'deliver', 'Marked as delivered out', `Mark WR-${w.number} as delivered out of store? The receipt closes.`)}>{working === w.id ? 'Saving…' : 'Delivered'}</button>}
                    <button type="button" className="small ghost" aria-label={`Print WR-${w.number}`} onClick={() => printReceipt(w)}>Print</button>
                  </div></td>
                </tr>
              ))}</tbody>
            </table></div>
            )}
            </>
          )}
        </>
      )}
      {table && <TableModal table={table} onClose={() => setTable(null)} onSaved={() => { setTable(null); reload(); }} />}
      {issuing && data && <IssueModal data={data} onClose={() => setIssuing(false)} onSaved={() => { setIssuing(false); reload(); }} />}
      {pledging && <PledgeModal row={pledging} onClose={() => setPledging(null)} onSaved={() => { setPledging(null); reload(); }} />}
    </div>
  );
}

function printReceipt(w: any) {
  const win = window.open('', '_blank', 'width=720,height=900');
  if (!win) return;
  const esc = (v: any) => String(v ?? '').replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c] as string));
  const rows: [string, any][] = [['Receipt', `WR-${w.number}`], ['Issued', formatDate(w.issued_on)], ['Lot', w.lot_ref], ['Commodity', w.item], ['Depositor', w.depositor || 'Own stock'],
    ['Store', w.location], ['Gross weight', `${Number(w.gross_kg).toLocaleString()} kg`], ['Moisture', w.moisture_pct != null ? `${w.moisture_pct}%` : ''], ['Grade', w.grade],
    ['Weight deduction', `${Number(w.weight_deduct_pct)}%`], ['Net weight', `${Number(w.net_kg).toLocaleString()} kg`], ['Pledge', w.pledge_status === 'pledged' ? `Pledged to ${w.pledgee}${w.pledge_ref ? ` (${w.pledge_ref})` : ''}` : 'Not pledged']];
  win.document.write(`<!doctype html><title>WR-${esc(w.number)}</title><style>body{font:14px system-ui;margin:40px}td{padding:6px 12px;border-bottom:1px solid #ddd}td:first-child{color:#555}</style>
    <h1>Warehouse receipt WR-${esc(w.number)}</h1><table>${rows.filter(([, v]) => v).map(([k, v]) => `<tr><td>${esc(k)}</td><td>${esc(v)}</td></tr>`).join('')}</table>
    <p style="margin-top:48px">Issued by: ____________________ &nbsp; Received by: ____________________</p><script>print()</script>`);
  win.document.close();
}

function TableModal({ table, onClose, onSaved }: { table: any; onClose: () => void; onSaved: () => void }) {
  const [name, setName] = useState(table.name || '');
  const [base, setBase] = useState(table.base_moisture ?? 14);
  const [bands, setBands] = useState<any[]>(table.moisture_bands || [{ from: 14, to: 16, weight_pct: 1.5, price_pct: 0 }]);
  const [grades, setGrades] = useState<any[]>(table.grades || [{ grade: 'A', weight_pct: 0, price_pct: 0 }]);
  const { busy, run } = useSubmit();
  const num = (v: any) => (v === '' || v == null ? 0 : Number(v));
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('save_quality_table', { p_id: table.id || null, p_name: name, p_base_moisture: Number(base),
          p_bands: bands.map((b) => ({ from: num(b.from), to: num(b.to), weight_pct: num(b.weight_pct), price_pct: num(b.price_pct) })),
          p_grades: grades.filter((g) => String(g.grade || '').trim()).map((g) => ({ grade: String(g.grade).trim().toUpperCase(), weight_pct: num(g.weight_pct), price_pct: num(g.price_pct) })) });
        toast.success('Quality table saved');
        onSaved();
      } catch (err: any) {
        toast.error('Could not save the table', { detail: err.message });
      }
    });
  };
  const cell = (list: any[], setList: (v: any[]) => void, i: number, k: string, label: string, type = 'number') => (
    <input aria-label={label} type={type} step="0.01" value={list[i][k]} onChange={(e) => setList(list.map((x, j) => j === i ? { ...x, [k]: e.target.value } : x))} />
  );
  return (
    <Modal title={table.id ? table.name : 'New quality table'} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Name<input required placeholder="Maize 2026" value={name} onChange={(e) => setName(e.target.value)} /></label>
          <label>Base moisture %<input type="number" step="0.01" value={base} onChange={(e) => setBase(e.target.value)} /></label>
        </div>
        <fieldset><legend>Moisture bands (from is included, to is not)</legend>
          <table><thead><tr><th>From %</th><th>To %</th><th>Weight off %</th><th>Price change %</th><th /></tr></thead>
            <tbody>{bands.map((_, i) => (
              <tr key={i}><td>{cell(bands, setBands, i, 'from', 'From')}</td><td>{cell(bands, setBands, i, 'to', 'To')}</td><td>{cell(bands, setBands, i, 'weight_pct', 'Weight off')}</td>
                <td>{cell(bands, setBands, i, 'price_pct', 'Price change')}</td><td><button type="button" className="small" onClick={() => setBands(bands.filter((__, j) => j !== i))}>Remove</button></td></tr>
            ))}</tbody></table>
          <button type="button" className="small" onClick={() => setBands([...bands, { from: '', to: '', weight_pct: '', price_pct: '' }])}>Add band</button>
        </fieldset>
        <fieldset><legend>Grades</legend>
          <table><thead><tr><th>Grade</th><th>Weight off %</th><th>Price change %</th><th /></tr></thead>
            <tbody>{grades.map((_, i) => (
              <tr key={i}><td>{cell(grades, setGrades, i, 'grade', 'Grade', 'text')}</td><td>{cell(grades, setGrades, i, 'weight_pct', 'Weight off')}</td>
                <td>{cell(grades, setGrades, i, 'price_pct', 'Price change')}</td><td><button type="button" className="small" onClick={() => setGrades(grades.filter((__, j) => j !== i))}>Remove</button></td></tr>
            ))}</tbody></table>
          <button type="button" className="small" onClick={() => setGrades([...grades, { grade: '', weight_pct: '', price_pct: '' }])}>Add grade</button>
        </fieldset>
        <div className="form-actions"><button className="primary" disabled={busy}>Save</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function IssueModal({ data, onClose, onSaved }: { data: any; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState<any>({ item_id: '', lot_id: '', lot_ref: '', depositor_id: '', location_id: '', quality_table_id: data.tables[0]?.id || '',
    gross_kg: '', moisture_pct: '', grade: '', base_price: '', issued_on: today(), notes: '' });
  const [preview, setPreview] = useState<any>(null);
  const [previewError, setPreviewError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: string) => (e: any) => setF({ ...f, [k]: e.target.value });

  // The database works out the adjustment, so the preview always matches the saved receipt
  useEffect(() => {
    if (!f.gross_kg) { setPreview(null); return; }
    const t = setTimeout(() => {
      inv('quality_adjust', { p_table: f.quality_table_id || null, p_gross: Number(f.gross_kg), p_moisture: f.moisture_pct === '' ? null : Number(f.moisture_pct),
        p_grade: f.grade || null, p_price: f.base_price === '' ? null : Number(f.base_price) })
        .then((r) => { setPreview(r); setPreviewError(''); }).catch((err) => { setPreview(null); setPreviewError(err.message); });
    }, 250);
    return () => clearTimeout(t);
  }, [f.gross_kg, f.moisture_pct, f.grade, f.base_price, f.quality_table_id]);

  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        const r = await inv('issue_warehouse_receipt', { p_data: f });
        toast.success(`Receipt WR-${r.number} issued`, { detail: `${Number(r.net_kg).toLocaleString()} kg net` });
        onSaved();
      } catch (err: any) {
        toast.error('Could not issue the receipt', { detail: err.message });
      }
    });
  };
  const grades = data.tables.find((t: any) => t.id === f.quality_table_id)?.grades || [];
  return (
    <Modal title="Issue a warehouse receipt" onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <div className="form-grid">
          <label>Commodity<select value={f.item_id} onChange={set('item_id')}><option value="">Not linked</option>{data.items.map((i: any) => <option key={i.id} value={i.id}>{i.name}</option>)}</select></label>
          <label>Stock lot<select value={f.lot_id} onChange={set('lot_id')}><option value="">None</option>{data.lots.filter((l: any) => !f.item_id || l.item_id === f.item_id).map((l: any) => <option key={l.id} value={l.id}>{l.lot_number}</option>)}</select></label>
          <label>Lot reference<input required={!f.lot_id} value={f.lot_ref} placeholder={f.lot_id ? 'Uses the lot number' : 'Truck or lot number'} onChange={set('lot_ref')} /></label>
          <label>Depositor<select value={f.depositor_id} onChange={set('depositor_id')}><option value="">Own stock</option>{data.customers.map((c: any) => <option key={c.id} value={c.id}>{c.name}</option>)}</select></label>
          <label>Store<select value={f.location_id} onChange={set('location_id')}><option value="">Not set</option>{data.locations.map((l: any) => <option key={l.id} value={l.id}>{l.name}</option>)}</select></label>
          <label>Quality table<select value={f.quality_table_id} onChange={set('quality_table_id')}><option value="">No adjustment</option>{data.tables.map((t: any) => <option key={t.id} value={t.id}>{t.name}</option>)}</select></label>
          <label>Gross weight kg<input required type="number" min="0.001" step="0.001" value={f.gross_kg} onChange={set('gross_kg')} /></label>
          <label>Moisture %<input type="number" min="0" max="100" step="0.01" value={f.moisture_pct} onChange={set('moisture_pct')} /></label>
          <label>Grade{grades.length ? <select value={f.grade} onChange={set('grade')}><option value="">Not graded</option>{grades.map((g: any) => <option key={g.grade} value={g.grade}>{g.grade}</option>)}</select> : <input value={f.grade} onChange={set('grade')} />}</label>
          <label>Base price per kg<input type="number" min="0" step="0.0001" value={f.base_price} onChange={set('base_price')} /></label>
          <label>Issued<input type="date" value={f.issued_on} onChange={set('issued_on')} /></label>
        </div>
        {previewError && <p className="error">{previewError}</p>}
        {preview && (
          <div className="stats">
            <div className="card"><span className="muted small">Weight off</span><b>{Number(preview.weight_deduct_pct)}%</b></div>
            <div className="card"><span className="muted small">Net weight</span><b>{Number(preview.net_kg).toLocaleString()} kg</b></div>
            {preview.adjusted_price != null && <div className="card"><span className="muted small">Adjusted price</span><b>{money(preview.adjusted_price)}</b><span className="muted small"> {Number(preview.price_adjust_pct)}%</span></div>}
            {preview.adjusted_price != null && <div className="card"><span className="muted small">Lot value</span><b>{money(Number(preview.net_kg) * Number(preview.adjusted_price))}</b></div>}
          </div>
        )}
        <label>Notes<textarea rows={2} value={f.notes} onChange={set('notes')} /></label>
        <div className="form-actions"><button className="primary" disabled={busy || !!previewError}>Issue receipt</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}

function PledgeModal({ row, onClose, onSaved }: { row: any; onClose: () => void; onSaved: () => void }) {
  const [pledgee, setPledgee] = useState('');
  const [ref, setRef] = useState('');
  const [amount, setAmount] = useState('');
  const { busy, run } = useSubmit();
  const save = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await inv('warehouse_receipt_action', { p_id: row.id, p_action: 'pledge', p_pledgee: pledgee, p_ref: ref, p_amount: amount === '' ? null : Number(amount) });
        toast.success(`WR-${row.number} pledged to ${pledgee}`);
        onSaved();
      } catch (err: any) {
        toast.error('Could not pledge the receipt', { detail: err.message });
      }
    });
  };
  return (
    <Modal title={`Pledge WR-${row.number}`} onClose={onClose}>
      <form className="stack" onSubmit={save}>
        <p className="small">While pledged, the goods can&apos;t be delivered out until the lender releases them.</p>
        <div className="form-grid">
          <label>Pledged to<input required placeholder="Bank or lender" value={pledgee} onChange={(e) => setPledgee(e.target.value)} /></label>
          <label>Loan or pledge reference<input value={ref} onChange={(e) => setRef(e.target.value)} /></label>
          <label>Amount lent against it<input type="number" min="0" step="0.01" value={amount} onChange={(e) => setAmount(e.target.value)} /></label>
        </div>
        <div className="form-actions"><button className="primary" disabled={busy}>Pledge</button><button type="button" onClick={onClose}>Cancel</button></div>
      </form>
    </Modal>
  );
}
