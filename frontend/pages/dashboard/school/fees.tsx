import { useEffect, useState } from 'react';
import Link from 'next/link';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import Modal from '@/components/Modal';
import SchoolNav from '@/components/SchoolNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

// School fees: the fee structure for each grade, one-click term invoicing to every family's fee account
// (siblings on one account share an invoice and get the sibling discount), and who is in arrears.
export default function Fees() {
  return <AppShell><FeesApp /></AppShell>;
}

type Item = { id: string; grade: string; name: string; amount: number; sibling_discount: boolean; position: number };
type Term = { id: string; name: string; starts_on: string | null; billed: number; total: number; discount: number };
type Arrear = { customer_id: string; account: string; students: string[] | null; invoices: number; due: number; oldest_due: string; days_overdue: number };
type Data = { currency: string | null; settings: { sibling_pct: number; due_days: number }; grades: string[]; items: Item[]; students: number; no_account: string[]; terms: Term[]; arrears: Arrear[] };

function FeesApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [item, setItem] = useState<Record<string, any> | null>(null);
  const [settings, setSettings] = useState<{ sibling_pct: string; due_days: string } | null>(null);
  const [billTerm, setBillTerm] = useState<Term | null>(null);
  const { busy, run } = useSubmit();

  const load = () => rpc<Data>('learning', 'school_fees').then((d) => { setData(d); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { load(); }, []);

  const save = (fn: string, params: Record<string, unknown>, done: string, after: () => void) => run(async () => {
    try { await rpc('learning', fn, params); toast.success(done); after(); await load(); } catch (err: any) { toast.error('Could not save', { detail: err.message }); }
  });

  const bill = (t: Term) => run(async () => {
    try {
      const r = await rpc<{ invoices: number; total: number; sibling_discount: number; already_billed: number; no_fee: number; no_fee_account: string[] }>('learning', 'school_fee_bill_term', { p_term: t.id, p_confirm: true });
      const parts = [`${r.invoices} ${r.invoices === 1 ? 'family invoice' : 'family invoices'} for ${money(r.total, cur)}`];
      if (r.sibling_discount) parts.push(`${money(r.sibling_discount, cur)} sibling discount`);
      if (r.already_billed) parts.push(`${r.already_billed} already billed for this term`);
      if (r.no_fee) parts.push(`${r.no_fee} in a grade with no fees set`);
      if (r.no_fee_account.length) parts.push(`no fee account yet for ${r.no_fee_account.join(', ')} (set it on the class page)`);
      (r.no_fee_account.length ? toast.info : toast.success)('Term invoices done', { detail: parts.join('. ') + '.' });
      setBillTerm(null);
      await load();
    } catch (err: any) { toast.error('Could not bill the term', { detail: err.message }); }
  });

  const cur = data?.currency || undefined;
  const byGrade = new Map<string, Item[]>();
  (data?.grades || []).forEach((g) => byGrade.set(g, []));
  (data?.items || []).forEach((i) => byGrade.set(i.grade, [...(byGrade.get(i.grade) || []), i]));
  const arrearsTotal = (data?.arrears || []).reduce((n, a) => n + Number(a.due), 0);

  return (
    <div className="stack">
      <SchoolNav />
      <div className="page-head">
        <div>
          <h1>Fees</h1>
          <p className="muted">What each grade pays per term, term invoices for every family in one go, and the families behind on fees.</p>
        </div>
        {data && (
          <div className="row-actions">
            <button onClick={() => setSettings({ sibling_pct: String(data.settings.sibling_pct), due_days: String(data.settings.due_days) })}>Sibling discount and terms</button>
            <button className="primary" onClick={() => setItem({ grade: data.grades[0] || '', name: '', amount: '', sibling_discount: true, position: '' })}>Add a fee</button>
          </div>
        )}
      </div>
      {error && <ErrorNotice message={error} onRetry={load} />}
      {!data ? (error ? null : <SkeletonTable rows={5} columns={4} />) : (
        <>
          <div className="stats">
            <div className="card"><div className="stat-label">Students enrolled</div><div className="stat-value">{data.students}</div></div>
            <div className="card"><div className="stat-label">Sibling discount</div><div className="stat-value">{data.settings.sibling_pct}%</div><div className="muted small">2nd child onward</div></div>
            <div className="card"><div className="stat-label">Families in arrears</div><div className="stat-value">{data.arrears.length}</div></div>
            <div className="card"><div className="stat-label">Overdue fees</div><div className="stat-value">{money(arrearsTotal, cur)}</div></div>
          </div>
          {data.no_account.length > 0 && (
            <div className="card"><p><strong>{data.no_account.length} {data.no_account.length === 1 ? 'student has' : 'students have'} no fee account</strong> and will be left out of term invoices: {data.no_account.join(', ')}. Link a fee account on the class page; give siblings the same account so they share one invoice.</p></div>
          )}

          <section className="card stack">
            <h2>Fee structure by grade</h2>
            {byGrade.size === 0 && <EmptyState compact icon="money" title="No grades yet" line="Add classes first; every class name (Grade 5, Year 9) gets its own fee list." />}
            {Array.from(byGrade.entries()).map(([grade, items]) => (
              <div key={grade} className="table-wrap">
                <table>
                  <caption className="left"><strong>{grade}</strong> · {money(items.reduce((n, i) => n + Number(i.amount), 0), cur)} per term</caption>
                  <thead><tr><th>Fee</th><th className="num">Per term</th><th>Sibling discount</th><th><span className="sr-only">Actions</span></th></tr></thead>
                  <tbody>
                    {items.length === 0 && <tr><td colSpan={4} className="muted">No fees set for {grade}</td></tr>}
                    {items.map((i) => (
                      <tr key={i.id}>
                        <td>{i.name}</td>
                        <td className="num">{money(i.amount, cur)}</td>
                        <td>{i.sibling_discount ? 'Yes' : 'No'}</td>
                        <td><div className="row-actions">
                          <button onClick={() => setItem({ ...i, amount: String(i.amount), position: String(i.position) })}>Edit</button>
                          <button className="ghost" onClick={() => save('school_fee_item_save', { p_data: { id: i.id, delete: true } }, 'Fee removed', () => {})}>Remove</button>
                        </div></td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            ))}
          </section>

          <section className="card stack">
            <h2>Term invoices</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Term</th><th className="num">Students billed</th><th className="num">Sibling discount</th><th className="num">Invoiced</th><th><span className="sr-only">Actions</span></th></tr></thead>
                <tbody>
                  {data.terms.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="calendar" title="No terms yet" line="Add the school terms on the Classes page first." /></td></tr>}
                  {data.terms.map((t) => (
                    <tr key={t.id}>
                      <td><strong>{t.name}</strong></td>
                      <td className="num">{t.billed} of {data.students}</td>
                      <td className="num">{money(t.discount, cur)}</td>
                      <td className="num">{money(t.total, cur)}</td>
                      <td><button onClick={() => setBillTerm(t)} disabled={t.billed >= data.students && data.students > 0}>{t.billed ? 'Bill the rest' : 'Bill this term'}</button></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>

          <section className="card stack">
            <h2>Arrears</h2>
            <div className="table-wrap">
              <table>
                <thead><tr><th>Fee account</th><th>Students</th><th className="num">Invoices</th><th className="num">Overdue</th><th>Oldest due</th></tr></thead>
                <tbody>
                  {data.arrears.length === 0 && <tr><td colSpan={5}><EmptyState compact icon="check" title="No one is behind" line="Families with fee or transport invoices past their due date show here." /></td></tr>}
                  {data.arrears.map((a) => (
                    <tr key={a.customer_id}>
                      <td><Link href="/dashboard/accounting/statements"><strong>{a.account}</strong></Link></td>
                      <td>{(a.students || []).join(', ') || '—'}</td>
                      <td className="num">{a.invoices}</td>
                      <td className="num">{money(a.due, cur)}</td>
                      <td>{a.oldest_due} <span className="muted small">({a.days_overdue} days)</span></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        </>
      )}

      {item && data && (
        <Modal title={item.id ? 'Edit fee' : 'Add a fee'} onClose={() => setItem(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save('school_fee_item_save', { p_data: { ...item, sibling_discount: String(item.sibling_discount) } }, 'Fee saved', () => setItem(null)); }}>
            <div className="form-grid">
              <label>Grade<select required value={item.grade} onChange={(e) => setItem({ ...item, grade: e.target.value })}><option value="">Choose…</option>{data.grades.map((g) => <option key={g} value={g}>{g}</option>)}</select></label>
              <label>Fee<input required maxLength={120} placeholder="Tuition" value={item.name} onChange={(e) => setItem({ ...item, name: e.target.value })} /></label>
              <label>Amount per term<input required inputMode="decimal" value={item.amount} onChange={(e) => setItem({ ...item, amount: e.target.value })} /></label>
              <label>Order<input inputMode="numeric" value={item.position} onChange={(e) => setItem({ ...item, position: e.target.value })} /></label>
              <label className="check"><input type="checkbox" checked={!!item.sibling_discount} onChange={(e) => setItem({ ...item, sibling_discount: e.target.checked })} />Sibling discount applies</label>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setItem(null)}>Cancel</button><button className="primary" disabled={busy}>Save fee</button></div>
          </form>
        </Modal>
      )}

      {settings && (
        <Modal title="Sibling discount and payment terms" onClose={() => setSettings(null)}>
          <form onSubmit={(e) => { e.preventDefault(); save('school_fee_settings_save', { p_sibling_pct: Number(settings.sibling_pct), p_due_days: Number(settings.due_days) }, 'Settings saved', () => setSettings(null)); }}>
            <p className="muted">Students who share a fee account are treated as siblings. The child with the highest fees pays in full; each further child gets this much off the fees marked for sibling discount.</p>
            <div className="form-grid">
              <label>Sibling discount %<input required inputMode="decimal" value={settings.sibling_pct} onChange={(e) => setSettings({ ...settings, sibling_pct: e.target.value })} /></label>
              <label>Days to pay<input required inputMode="numeric" value={settings.due_days} onChange={(e) => setSettings({ ...settings, due_days: e.target.value })} /></label>
            </div>
            <div className="modal-actions"><button type="button" onClick={() => setSettings(null)}>Cancel</button><button className="primary" disabled={busy}>Save</button></div>
          </form>
        </Modal>
      )}

      {billTerm && data && (
        <Modal title={`Bill ${billTerm.name}`} onClose={() => setBillTerm(null)}>
          <p>This issues one invoice per family fee account for {billTerm.name}, due in {data.settings.due_days} days, with a {data.settings.sibling_pct}% sibling discount from the second child. Students already billed for this term are skipped.</p>
          <div className="modal-actions"><button type="button" onClick={() => setBillTerm(null)}>Cancel</button><button className="primary" disabled={busy} onClick={() => bill(billTerm)}>Issue term invoices</button></div>
        </Modal>
      )}
    </div>
  );
}
