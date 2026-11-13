import { amount, cents } from '@/components/ShopNav';

// Instalment terms, shared by the Instalments page and the register
export const FREQ: Record<string, string> = { week: 'Weekly', fortnight: 'Every two weeks', month: 'Monthly' };

export function TermsFields({ form, setForm, total, currency, lockDown }: { form: any; setForm: (f: any) => void; total: number; currency: string; lockDown?: number }) {
  const down = cents((lockDown || 0) + (Number(form.down_payment) || 0));
  const each = Number(form.count) > 0 ? Math.floor(((total - down) / Number(form.count)) * 100) / 100 : 0;
  return (
    <>
      <div className="form-grid">
        <label>Down payment now ({currency})<input type="number" min="0" step="0.01" value={form.down_payment} onChange={(e) => setForm({ ...form, down_payment: e.target.value })} /></label>
        <label>Paid by
          <select value={form.down_method} onChange={(e) => setForm({ ...form, down_method: e.target.value })}><option value="cash">Cash</option><option value="card">Card</option><option value="bank">Bank transfer</option></select>
        </label>
        <label>Instalments<input type="number" min={1} max={60} required value={form.count} onChange={(e) => setForm({ ...form, count: e.target.value })} /></label>
        <label>How often
          <select value={form.frequency} onChange={(e) => setForm({ ...form, frequency: e.target.value })}>{Object.entries(FREQ).map(([k, v]) => <option key={k} value={k}>{v}</option>)}</select>
        </label>
        <label>First instalment due<input type="date" required value={form.first_due} onChange={(e) => setForm({ ...form, first_due: e.target.value })} /></label>
        <label style={{ gridColumn: '1 / -1' }}>Note<input maxLength={500} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} placeholder="ID checked, guarantor, serial number…" /></label>
      </div>
      {each > 0 && <p className="muted">{amount(down, currency)} down, then {form.count} × about {amount(each, currency)} ({FREQ[form.frequency]?.toLowerCase()}).</p>}
    </>
  );
}

export const defaultTerms = () => {
  const d = new Date(); d.setMonth(d.getMonth() + 1);
  return { down_payment: '', down_method: 'cash', count: '6', frequency: 'month', first_due: d.toISOString().slice(0, 10), note: '' };
};

