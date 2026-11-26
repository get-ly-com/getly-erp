import { useRouter } from 'next/router';
import { FormEvent, useCallback, useEffect, useMemo, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead, rowOpener, styles } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldError from '@/components/FieldError';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { formatDate, isUuid, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import { confirmDialog } from '@/components/ConfirmDialog';

// Zakat worked out from the ledger (migration 849). Managers only. An estimate for a zakat adviser to check.

export default function Zakat() {
  return <AppShell><ZakatApp /></AppShell>;
}

type Basis = 'gregorian' | 'hijri';
type Treatment = 'add' | 'deduct' | 'ignore';
type Status = 'draft' | 'final' | 'filed';
type MethodLine = { key: string; label: string; treatment: 'add' | 'deduct'; help: string };
type MethodConfig = {
  rates: Record<Basis, number>; year_days: Record<Basis, number>; floor_line: string | null; prior_earnings_line: string | null;
  ownership_share: boolean; nisab: boolean; lines: MethodLine[]; notes?: string[];
};
type Method = { code: string; name: string; country: string | null; summary: string; config: MethodConfig };
type MapRow = { account_id: string; code: string; name: string; type: string; is_active: boolean; line_key: string | null; treatment: Treatment; is_saved: boolean };
type Option = { id: string; name: string; type: string };
type Person = { id: string; name: string; email: string; role: string; is_me: boolean };
type CalcSummary = {
  id: string; period_start: string; period_end: string; period_basis: Basis; hijri_label: string; version: number; status: Status;
  method_code: string; method_name: string; zakat_base: number; rate: number; zakat_due: number; currency: string | null;
  filed_on: string | null; filing_reference: string | null; posted: boolean; is_latest: boolean; created_by: string | null;
  created_at: string; calculated_at: string;
};
type Overview = {
  settings: { saved: boolean; method_code: string; period_basis: Basis; expense_account_id: string | null; payable_account_id: string | null };
  method: string; home_country: string | null; fiscal_year_start: string; base_currency: string | null; lock_date: string | null;
  can_post: boolean; methods: Method[]; mapping: MapRow[]; accounts: Option[]; calcs: CalcSummary[]; people: Person[];
};
type Source = { account_id: string | null; code: string | null; name: string; type: string; treatment: Treatment; amount: number; signed: number; is_saved: boolean };
type Adjustment = { id: string; line_key: string; reason: string; amount: number; created_by: string | null; created_at: string };
type Line = { key: string; label: string; treatment: string; help: string; sources: Source[]; adjustments: Adjustment[]; ledger_total: number; adjustments_total: number; total: number };
type Calc = {
  id: string; period_start: string; period_end: string; period_basis: Basis; hijri_label: string; version: number; status: Status;
  method_code: string; method_name: string; config: MethodConfig; lines: Line[]; ledger_base: number; adjustments_total: number;
  base_before_floor: number; floor_amount: number | null; floor_applied: boolean; zakat_base: number; days: number; rate: number;
  nisab: number | null; below_nisab: boolean; share_pct: number; zakat_on_base: number; zakat_share: number; credits: number;
  credits_note: string; zakat_due: number; currency: string | null; note: string; filed_on: string | null; filing_reference: string | null;
  posted: boolean; entry_number: number | null; entry_reversed: boolean; lock_date: string | null; ledger_changed: boolean;
  calculated_at: string; created_by: string | null; finalised_at: string | null; versions: CalcSummary[]; people: Person[];
};
type CalcForm = {
  start: string; end: string; basis: Basis; hijri_label: string; method: string;
  nisab: string; share_pct: string; credits: string; credits_note: string; note: string;
};

const STATUS: Record<Status, { label: string; cls: string }> = {
  draft: { label: 'Draft', cls: 'pending' },
  final: { label: 'Final', cls: 'info' },
  filed: { label: 'Filed', cls: 'posted' }
};
const TYPE: Record<string, string> = { asset: 'Asset', liability: 'Liability', equity: 'Equity', revenue: 'Revenue', expense: 'Expense' };
const iso = (d: Date) => d.toISOString().slice(0, 10);
const addDays = (date: string, n: number) => iso(new Date(Date.UTC(+date.slice(0, 4), +date.slice(5, 7) - 1, +date.slice(8, 10) + n)));
const pct = (v: number) => `${Number(v).toFixed(4).replace(/0+$/, '').replace(/\.$/, '')}%`;

function Pill({ status }: { status: Status }) {
  return <span className={`badge ${STATUS[status].cls}`}>{STATUS[status].label}</span>;
}

function Notice() {
  return (
    <div className={`card ${styles.attention}`} role="note" aria-label="About this estimate">
      <strong>This is an estimate. Check it with your zakat adviser.</strong>
      <p className="muted">It is worked out from your ledger with a simplified method and is not religious or tax advice. The zakat rules, what counts in the base and the rate that applies depend on your circumstances and your authority.</p>
    </div>
  );
}

// ---------- periods ----------

// Completed financial years from the country pack's year start (MM-DD), newest first
function financialYears(start: string, count = 3) {
  const [mm, dd] = (start || '01-01').split('-').map(Number);
  const now = today();
  let y = Number(now.slice(0, 4));
  const startOf = (year: number) => iso(new Date(Date.UTC(year, mm - 1, dd)));
  if (startOf(y) > now) y -= 1;
  const out: { label: string; start: string; end: string }[] = [];
  for (let i = 1; i <= count; i += 1) {
    const s = startOf(y - i);
    const e = addDays(startOf(y - i + 1), -1);
    out.push({ label: s.slice(5) === '01-01' ? `Financial year ${s.slice(0, 4)}` : `Financial year ${s.slice(0, 4)}-${e.slice(2, 4)}`, start: s, end: e });
  }
  return out;
}

// Hijri (Umm al-Qura) dates from the browser's calendar support; null where it is not available
function hijriParts(d: Date): { y: number; m: number; d: number } | null {
  try {
    const fmt = new Intl.DateTimeFormat('en-u-ca-islamic-umalqura-nu-latn', { year: 'numeric', month: 'numeric', day: 'numeric', timeZone: 'UTC' });
    if (!fmt.resolvedOptions().calendar.startsWith('islamic')) return null;
    const parts = fmt.formatToParts(d);
    const get = (t: string) => parseInt(parts.find((p) => p.type === t)?.value || '', 10);
    const r = { y: get('year'), m: get('month'), d: get('day') };
    return Number.isFinite(r.y) && Number.isFinite(r.m) && Number.isFinite(r.d) ? r : null;
  } catch {
    return null;
  }
}

function hijriNewYear(year: number): string | null {
  const epoch = Date.UTC(622, 6, 19);
  const guess = epoch + (year - 1) * 354.36707 * 86400000;
  for (let off = -20; off <= 20; off += 1) {
    const d = new Date(guess + off * 86400000);
    const h = hijriParts(d);
    if (!h) return null;
    if (h.y === year && h.m === 1 && h.d === 1) return iso(d);
  }
  return null;
}

function hijriYears(count = 3) {
  const now = hijriParts(new Date());
  if (!now) return [];
  const out: { label: string; start: string; end: string }[] = [];
  for (let i = 1; i <= count; i += 1) {
    const y = now.y - i;
    const s = hijriNewYear(y);
    const next = hijriNewYear(y + 1);
    if (s && next) out.push({ label: `${y} AH`, start: s, end: addDays(next, -1) });
  }
  return out;
}

// ---------- page ----------

function ZakatApp() {
  const router = useRouter();
  const id = typeof router.query.id === 'string' && isUuid(router.query.id) ? router.query.id : null;
  const [data, setData] = useState<Overview | null>(null);
  const [mapMethod, setMapMethod] = useState<string | null>(null);
  const [error, setError] = useState('');

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'zakat_overview', { p_method: mapMethod }));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, [mapMethod]);
  useEffect(() => { load(); }, [load]);

  const open = (cid: string | null) => router.push(cid ? { pathname: router.pathname, query: { id: cid } } : { pathname: router.pathname }, undefined, { shallow: true });

  const head = <PageHead title="Zakat" line="Work out zakat from your ledger: map each account to the zakat base, pull the balances at the period end, adjust with reasons, and keep each version until it is filed." />;

  if (error && !data) return <div className="stack"><AccountingNav />{head}<Notice /><ErrorNotice title="Zakat didn’t load" message={error} onRetry={load} /></div>;
  if (!data) return <div className="stack"><AccountingNav />{head}<SkeletonTable rows={4} columns={5} /></div>;

  return (
    <div className="stack">
      <AccountingNav />
      {head}
      <Notice />
      <ErrorNotice message={error} onRetry={load} />
      {id ? (
        <CalcView id={id} overview={data} onBack={() => { open(null); load(); }} onOpen={(cid) => { open(cid); load(); }} />
      ) : (
        <>
          <NewCalc data={data} onDone={(cid) => { open(cid); load(); }} />
          <CalcList data={data} onOpen={open} />
          <Settings data={data} onSaved={load} />
          <Mapping data={data} method={mapMethod || data.method} onMethod={setMapMethod} onSaved={load} />
        </>
      )}
    </div>
  );
}

function methodOf(data: Overview, code: string) {
  return data.methods.find((m) => m.code === code) || data.methods[0];
}

function NewCalc({ data, onDone }: { data: Overview; onDone: (id: string) => void }) {
  const fys = useMemo(() => financialYears(data.fiscal_year_start), [data.fiscal_year_start]);
  const hys = useMemo(() => hijriYears(), []);
  const [form, setForm] = useState<CalcForm>(() => ({
    start: fys[0]?.start || '', end: fys[0]?.end || '', basis: data.settings.period_basis, hijri_label: '',
    method: data.settings.method_code, nisab: '', share_pct: '100', credits: '', credits_note: '', note: ''
  }));
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const m = methodOf(data, form.method);
  const days = form.start && form.end ? Math.round((Date.parse(form.end) - Date.parse(form.start)) / 86400000) + 1 : 0;

  const pick = (value: string) => {
    const [kind, idx] = value.split(':');
    const list = kind === 'h' ? hys : fys;
    const p = list[Number(idx)];
    if (!p) return;
    setForm({ ...form, start: p.start, end: p.end, basis: kind === 'h' ? 'hijri' : 'gregorian', hijri_label: kind === 'h' ? p.label : '' });
  };

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        const cid = await rpc<string>('accounting', 'zakat_calculate', {
          p_id: null,
          p: { ...form, nisab: m.config.nisab ? form.nisab : '', share_pct: m.config.ownership_share ? form.share_pct : '100' }
        });
        toast.success('Zakat calculated', { detail: 'Saved as a draft. Check the lines and adjust where needed.' });
        setErr('');
        onDone(cid);
      } catch (e: any) {
        setErr(e.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={submit}>
      <h2>New calculation</h2>
      <p className="muted">Zakat is usually worked out for your financial year. You can use a Hijri year instead. Balances come from the trial balance at the period end.</p>
      <div className="form-grid">
        <label>Quick pick
          <select value="" onChange={(e) => pick(e.target.value)}>
            <option value="">Choose a year</option>
            {fys.map((p, i) => <option key={p.start} value={`f:${i}`}>{p.label} ({formatDate(p.start)} to {formatDate(p.end)})</option>)}
            {hys.map((p, i) => <option key={p.start} value={`h:${i}`}>Hijri year {p.label} ({formatDate(p.start)} to {formatDate(p.end)})</option>)}
          </select>
        </label>
        <label>From<input required type="date" value={form.start} onChange={(e) => setForm({ ...form, start: e.target.value })} /></label>
        <label>To<input required type="date" max={today()} value={form.end} onChange={(e) => setForm({ ...form, end: e.target.value })} /></label>
        <label>Year type
          <select value={form.basis} onChange={(e) => setForm({ ...form, basis: e.target.value as Basis })}>
            <option value="gregorian">Gregorian ({m.config.rates.gregorian}% for {m.config.year_days.gregorian} days)</option>
            <option value="hijri">Hijri ({m.config.rates.hijri}% for {m.config.year_days.hijri} days)</option>
          </select>
        </label>
        {form.basis === 'hijri' && <label>Hijri year label<input maxLength={40} placeholder="For example 1446 AH" value={form.hijri_label} onChange={(e) => setForm({ ...form, hijri_label: e.target.value })} /></label>}
        <label>Method
          <select value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })}>
            {data.methods.map((x) => <option key={x.code} value={x.code}>{x.name}</option>)}
          </select>
        </label>
        {m.config.ownership_share && <label>Saudi and GCC owned share (%)<input type="number" min="0" max="100" step="0.01" value={form.share_pct} onChange={(e) => setForm({ ...form, share_pct: e.target.value })} /></label>}
        {m.config.nisab && <label>Nisab in {data.base_currency || 'your currency'} (optional)<input type="number" min="0" step="0.01" value={form.nisab} onChange={(e) => setForm({ ...form, nisab: e.target.value })} /></label>}
        <label>Zakat already paid or deducted at source<input type="number" min="0" step="0.01" value={form.credits} onChange={(e) => setForm({ ...form, credits: e.target.value })} /></label>
        {Number(form.credits) > 0 && <label>What was already paid<input maxLength={500} value={form.credits_note} onChange={(e) => setForm({ ...form, credits_note: e.target.value })} /></label>}
        <label>Note<input maxLength={2000} value={form.note} onChange={(e) => setForm({ ...form, note: e.target.value })} /></label>
      </div>
      <p className="muted">{m.summary}</p>
      {days > 0 && days !== m.config.year_days[form.basis] && days !== m.config.year_days[form.basis] + 1 && (
        <p className="muted">This period is {days} days, so the rate is worked out pro rata from {m.config.rates[form.basis]}% for a {m.config.year_days[form.basis]}-day year.</p>
      )}
      {err && <FieldError block>{err}</FieldError>}
      <div className="form-actions"><button className="primary" disabled={busy}>Calculate</button></div>
    </form>
  );
}

function CalcList({ data, onOpen }: { data: Overview; onOpen: (id: string) => void }) {
  return (
    <div className="card table-wrap">
      <h2>Calculations</h2>
      {data.calcs.length === 0 ? (
        <EmptyState compact icon="money" title="No zakat calculations yet" line="Pick a year above and calculate. Each run is saved as a version you can check, finalise and file." />
      ) : (
        <table className={styles.collapse}>
          <thead><tr><th>Period</th><th className={styles.lo}>Method</th><th className="num">Base</th><th className="num">Zakat due</th><th>Status</th></tr></thead>
          <tbody>
            {data.calcs.map((c) => (
              <tr key={c.id} {...rowOpener(() => onOpen(c.id))}>
                <td>
                  <strong>{formatDate(c.period_start)} to {formatDate(c.period_end)}</strong>
                  <div className="muted">Version {c.version}{c.hijri_label && ` · ${c.hijri_label}`}{!c.is_latest && ' · superseded'}</div>
                </td>
                <td className={styles.lo}>{c.method_name}</td>
                <td className="num">{money(c.zakat_base, c.currency || undefined)}</td>
                <td className="num">{money(c.zakat_due, c.currency || undefined)} <span className="muted">at {pct(c.rate)}</span></td>
                <td><Pill status={c.status} />{c.filing_reference && <div className="muted">{c.filing_reference}</div>}{c.posted && <div className="muted">Accrual posted</div>}</td>
              </tr>
            ))}
          </tbody>
        </table>
      )}
    </div>
  );
}

function Settings({ data, onSaved }: { data: Overview; onSaved: () => void }) {
  const [form, setForm] = useState({
    method: data.settings.method_code, basis: data.settings.period_basis,
    expense: data.settings.expense_account_id || '', payable: data.settings.payable_account_id || ''
  });
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  const m = methodOf(data, form.method);

  const submit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'zakat_save_settings', { p_method: form.method, p_basis: form.basis, p_expense: form.expense || null, p_payable: form.payable || null });
        toast.success('Zakat settings saved');
        setErr('');
        onSaved();
      } catch (e: any) {
        setErr(e.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={submit}>
      <h2>Settings</h2>
      <div className="form-grid">
        <label>Usual method
          <select value={form.method} onChange={(e) => setForm({ ...form, method: e.target.value })}>
            {data.methods.map((x) => <option key={x.code} value={x.code}>{x.name}</option>)}
          </select>
        </label>
        <label>Usual year type
          <select value={form.basis} onChange={(e) => setForm({ ...form, basis: e.target.value as Basis })}>
            <option value="gregorian">Gregorian year</option>
            <option value="hijri">Hijri year</option>
          </select>
        </label>
        <label>Zakat expense account
          <select value={form.expense} onChange={(e) => setForm({ ...form, expense: e.target.value })}>
            <option value="">Find or create one when posting</option>
            {data.accounts.filter((a) => a.type === 'expense').map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
          </select>
        </label>
        <label>Zakat payable account
          <select value={form.payable} onChange={(e) => setForm({ ...form, payable: e.target.value })}>
            <option value="">Find or create one when posting</option>
            {data.accounts.filter((a) => a.type === 'liability').map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
          </select>
        </label>
      </div>
      <p className="muted">{m.summary}</p>
      {m.config.notes && m.config.notes.length > 0 && <ul className="muted">{m.config.notes.map((n) => <li key={n}>{n}</li>)}</ul>}
      {err && <FieldError block>{err}</FieldError>}
      <div className="form-actions"><button disabled={busy}>Save settings</button></div>
    </form>
  );
}

function Mapping({ data, method, onMethod, onSaved }: { data: Overview; method: string; onMethod: (m: string) => void; onSaved: () => void }) {
  const m = methodOf(data, method);
  const [edits, setEdits] = useState<Record<string, { line_key: string | null; treatment: Treatment }>>({});
  const [filter, setFilter] = useState<'all' | 'counted' | 'ignored'>('all');
  const [err, setErr] = useState('');
  const { busy, run } = useSubmit();
  useEffect(() => { setEdits({}); }, [method, data]);

  const rowOf = (r: MapRow) => edits[r.account_id] || { line_key: r.line_key, treatment: r.treatment };
  const changed = Object.keys(edits).length;
  const rows = data.mapping.filter((r) => {
    const t = rowOf(r).treatment;
    return filter === 'all' || (filter === 'ignored' ? t === 'ignore' : t !== 'ignore');
  });

  const setLine = (r: MapRow, key: string) => {
    if (key === '') return setEdits({ ...edits, [r.account_id]: { line_key: null, treatment: 'ignore' } });
    const line = m.config.lines.find((l) => l.key === key);
    const cur = rowOf(r);
    setEdits({ ...edits, [r.account_id]: { line_key: key, treatment: cur.treatment === 'ignore' || cur.line_key !== key ? (line?.treatment || 'add') : cur.treatment } });
  };

  const save = () => run(async () => {
    try {
      const rowsOut = Object.entries(edits).map(([account_id, v]) => ({ account_id, ...v }));
      await rpc('accounting', 'zakat_save_mapping', { p_method: method, p_rows: rowsOut });
      toast.success(`Mapping saved for ${rowsOut.length} ${rowsOut.length === 1 ? 'account' : 'accounts'}`, { detail: 'Recalculate a draft to use it.' });
      setErr('');
      onSaved();
    } catch (e: any) {
      setErr(e.message);
    }
  });

  const reset = async (accountId: string | null) => {
    if (!accountId && !(await confirmDialog('Put every account back to the starter mapping for this method?'))) return;
    run(async () => {
      try {
        await rpc('accounting', 'zakat_reset_mapping', { p_method: method, p_account: accountId });
        toast.success(accountId ? 'Account back to the starter mapping' : 'Mapping reset to the starter rules');
        setErr('');
        onSaved();
      } catch (e: any) {
        setErr(e.message);
      }
    });
  };

  return (
    <div className="card table-wrap">
      <h2>Account mapping</h2>
      <p className="muted">Each account goes to a line of the zakat base as an addition or a deduction, or is ignored. Accounts you have not saved follow the starter rules, which go by account type and name. Balance sheet accounts use the balance at the period end; revenue and expenses use the movement in the period.</p>
      <div className="form-grid">
        <label>Method
          <select value={method} onChange={(e) => onMethod(e.target.value)}>
            {data.methods.map((x) => <option key={x.code} value={x.code}>{x.name}</option>)}
          </select>
        </label>
        <label>Show
          <select value={filter} onChange={(e) => setFilter(e.target.value as typeof filter)}>
            <option value="all">All accounts</option>
            <option value="counted">Added or deducted</option>
            <option value="ignored">Ignored</option>
          </select>
        </label>
      </div>
      {rows.length === 0 ? (
        <p className="muted">No accounts to show.</p>
      ) : (
        <table className={styles.collapse}>
          <thead><tr><th>Account</th><th className={styles.lo}>Type</th><th>Zakat base line</th><th>Treatment</th><th className={styles.lo} /></tr></thead>
          <tbody>
            {rows.map((r) => {
              const v = rowOf(r);
              return (
                <tr key={r.account_id}>
                  <td>{r.code} {r.name}{!r.is_active && <span className="muted"> inactive</span>}<div className="muted">{edits[r.account_id] ? 'Changed, not saved' : r.is_saved ? 'Saved' : 'Starter'}</div></td>
                  <td className={styles.lo}>{TYPE[r.type] || r.type}</td>
                  <td>
                    <select aria-label={`Zakat base line for ${r.code} ${r.name}`} value={v.line_key || ''} onChange={(e) => setLine(r, e.target.value)}>
                      <option value="">Ignore</option>
                      {m.config.lines.map((l) => <option key={l.key} value={l.key}>{l.label}</option>)}
                    </select>
                  </td>
                  <td>
                    <select aria-label={`Treatment for ${r.code} ${r.name}`} value={v.treatment} disabled={!v.line_key}
                      onChange={(e) => setEdits({ ...edits, [r.account_id]: { line_key: v.line_key, treatment: e.target.value as Treatment } })}>
                      {!v.line_key && <option value="ignore">Ignore</option>}
                      <option value="add">Add</option>
                      <option value="deduct">Deduct</option>
                    </select>
                  </td>
                  <td className={`num ${styles.lo}`}>{r.is_saved && !edits[r.account_id] && <button type="button" className="ghost small" disabled={busy} onClick={() => reset(r.account_id)}>Use starter</button>}</td>
                </tr>
              );
            })}
          </tbody>
        </table>
      )}
      {err && <FieldError block>{err}</FieldError>}
      <div className="form-actions">
        <button type="button" className="ghost" disabled={busy || !data.mapping.some((r) => r.is_saved)} onClick={() => reset(null)}>Reset all to starter</button>
        {changed > 0 && <button type="button" onClick={() => setEdits({})}>Discard changes</button>}
        <button type="button" className="primary" disabled={busy || changed === 0} onClick={save}>{changed ? `Save ${changed} ${changed === 1 ? 'change' : 'changes'}` : 'No changes'}</button>
      </div>
    </div>
  );
}

// ---------- one calculation ----------

function CalcView({ id, overview, onBack, onOpen }: { id: string; overview: Overview; onBack: () => void; onOpen: (id: string) => void }) {
  const [calc, setCalc] = useState<Calc | null>(null);
  const [error, setError] = useState('');
  const [edit, setEdit] = useState<CalcForm | null>(null);
  const [adj, setAdj] = useState<null | { id: string | null; line: string; direction: 'up' | 'down'; amount: string; reason: string }>(null);
  const [filing, setFiling] = useState<null | { date: string; reference: string }>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try {
      setCalc(await rpc<Calc>('accounting', 'zakat_calc', { p_id: id }));
      setError('');
    } catch (e: any) {
      setError(e.message);
    }
  }, [id]);
  useEffect(() => { load(); }, [load]);

  const act = (fn: () => Promise<void>) => run(async () => {
    try {
      await fn();
      await load();
    } catch (e: any) {
      setError(e.message);
    }
  });

  if (!calc) {
    return error ? <ErrorNotice title="This calculation didn’t load" message={error} onRetry={load} /> : <SkeletonTable rows={6} columns={3} />;
  }

  const cur = calc.currency || undefined;
  const draft = calc.status === 'draft';
  const person = (uid: string | null) => calc.people.find((p) => p.id === uid)?.name || 'Someone';
  const lines = calc.config.lines.map((l) => ({ key: l.key, label: l.label })).concat([{ key: 'other', label: 'Other adjustments' }]);
  const fullYear = calc.days === calc.config.year_days[calc.period_basis] || calc.days === calc.config.year_days[calc.period_basis] + 1;
  const latestFinalOther = calc.versions.some((v) => v.id !== calc.id && v.status === 'final');

  const recalc = (event?: FormEvent) => {
    event?.preventDefault();
    act(async () => {
      await rpc('accounting', 'zakat_calculate', { p_id: calc.id, p: edit ? { ...edit } : {} });
      toast.success('Recalculated from the ledger');
      setEdit(null);
    });
  };

  const newVersion = () => run(async () => {
    try {
      const cid = await rpc<string>('accounting', 'zakat_calculate', {
        p_id: null,
        p: { start: calc.period_start, end: calc.period_end, basis: calc.period_basis, hijri_label: calc.hijri_label, method: calc.method_code,
          nisab: calc.nisab === null ? '' : String(calc.nisab), share_pct: String(calc.share_pct), credits: String(calc.credits),
          credits_note: calc.credits_note, note: calc.note }
      });
      toast.success('New version created', { detail: 'Adjustments were carried over. It starts as a draft.' });
      onOpen(cid);
    } catch (e: any) {
      setError(e.message);
    }
  });

  const setStatus = (status: Status, extra: Record<string, unknown> = {}) => act(async () => {
    await rpc('accounting', 'zakat_set_status', { p_id: calc.id, p_status: status, p_filed_on: null, p_reference: null, ...extra });
    toast.success(status === 'final' ? 'Marked final' : status === 'filed' ? 'Recorded as filed' : 'Reopened as a draft');
    setFiling(null);
  });

  const post = async () => (await confirmDialog(`Post ${money(calc.zakat_due, cur)} as zakat expense and zakat payable on ${formatDate(calc.period_end)}?`)) && act(async () => {
    await rpc('accounting', 'zakat_post_journal', { p_id: calc.id });
    toast.success('Accrual posted', { detail: 'Dr Zakat expense / Cr Zakat payable' });
  });

  const reverse = async () => (await confirmDialog('Reverse the zakat accrual? A reversing entry is posted today.')) && act(async () => {
    await rpc('accounting', 'zakat_reverse_journal', { p_id: calc.id });
    toast.success('Accrual reversed');
  });

  const remove = async () => (await confirmDialog(`Delete draft version ${calc.version}? This cannot be undone.`)) && run(async () => {
    try {
      await rpc('accounting', 'zakat_delete', { p_kind: 'calc', p_id: calc.id });
      toast.success(`Deleted version ${calc.version}`);
      onBack();
    } catch (e: any) {
      setError(e.message);
    }
  });

  const saveAdj = (event: FormEvent) => {
    event.preventDefault();
    if (!adj) return;
    act(async () => {
      const amount = Math.abs(Number(adj.amount)) * (adj.direction === 'down' ? -1 : 1);
      await rpc('accounting', 'zakat_save_adjustment', { p_calc: calc.id, p_id: adj.id, p_line: adj.line, p_reason: adj.reason, p_amount: amount });
      toast.success('Adjustment saved');
      setAdj(null);
    });
  };

  const removeAdj = async (a: Adjustment) => (await confirmDialog(`Remove the adjustment "${a.reason}"?`)) && act(async () => {
    await rpc('accounting', 'zakat_delete', { p_kind: 'adjustment', p_id: a.id });
    toast.success('Adjustment removed');
  });

  return (
    <>
      <div className="card">
        <div className="form-actions" style={{ justifyContent: 'space-between' }}>
          <button type="button" className="ghost" onClick={onBack}>All calculations</button>
          <Pill status={calc.status} />
        </div>
        <h2>{formatDate(calc.period_start)} to {formatDate(calc.period_end)} · version {calc.version}</h2>
        <p className="muted">
          {calc.method_name} · {calc.period_basis === 'hijri' ? `Hijri year${calc.hijri_label ? ` ${calc.hijri_label}` : ''}` : 'Gregorian year'} · {calc.days} days ·
          calculated {new Date(calc.calculated_at).toLocaleString()}
          {calc.filed_on && <> · filed {formatDate(calc.filed_on)}, reference {calc.filing_reference}</>}
        </p>
        {calc.note && <p>{calc.note}</p>}
        {calc.ledger_changed && (
          <FieldError block>Entries dated in this period were posted after this calculation. {draft ? 'Recalculate to include them.' : 'Start a new version to include them.'}</FieldError>
        )}
        {error && <FieldError block>{error}</FieldError>}
        <div className="form-actions">
          {draft && <button type="button" className="ghost" disabled={busy} onClick={remove}>Delete draft</button>}
          {draft && <button type="button" disabled={busy} onClick={() => setEdit({
            start: calc.period_start, end: calc.period_end, basis: calc.period_basis, hijri_label: calc.hijri_label, method: calc.method_code,
            nisab: calc.nisab === null ? '' : String(calc.nisab), share_pct: String(calc.share_pct), credits: String(calc.credits),
            credits_note: calc.credits_note, note: calc.note })}>Change inputs</button>}
          {draft && <button type="button" disabled={busy} onClick={() => recalc()}>Recalculate</button>}
          {draft && <button type="button" className="primary" disabled={busy || latestFinalOther} title={latestFinalOther ? 'Another version of this period is final' : undefined} onClick={() => setStatus('final')}>Make final</button>}
          {calc.status === 'final' && <button type="button" disabled={busy || (calc.posted && !calc.entry_reversed)} onClick={() => setStatus('draft')}>Reopen</button>}
          {calc.status === 'final' && <button type="button" className="primary" disabled={busy} onClick={() => setFiling({ date: today(), reference: '' })}>Record as filed</button>}
          {!draft && <button type="button" disabled={busy} onClick={newVersion}>New version</button>}
        </div>
      </div>

      {edit && (
        <form className="card" onSubmit={recalc}>
          <h2>Change inputs</h2>
          <div className="form-grid">
            <label>From<input required type="date" value={edit.start} onChange={(e) => setEdit({ ...edit, start: e.target.value })} /></label>
            <label>To<input required type="date" max={today()} value={edit.end} onChange={(e) => setEdit({ ...edit, end: e.target.value })} /></label>
            <label>Year type
              <select value={edit.basis} onChange={(e) => setEdit({ ...edit, basis: e.target.value as Basis })}>
                <option value="gregorian">Gregorian</option>
                <option value="hijri">Hijri</option>
              </select>
            </label>
            {edit.basis === 'hijri' && <label>Hijri year label<input maxLength={40} value={edit.hijri_label} onChange={(e) => setEdit({ ...edit, hijri_label: e.target.value })} /></label>}
            <label>Method
              <select value={edit.method} onChange={(e) => setEdit({ ...edit, method: e.target.value })}>
                {overview.methods.map((x) => <option key={x.code} value={x.code}>{x.name}</option>)}
              </select>
            </label>
            {methodOf(overview, edit.method).config.ownership_share && <label>Saudi and GCC owned share (%)<input type="number" min="0" max="100" step="0.01" value={edit.share_pct} onChange={(e) => setEdit({ ...edit, share_pct: e.target.value })} /></label>}
            {methodOf(overview, edit.method).config.nisab && <label>Nisab (optional)<input type="number" min="0" step="0.01" value={edit.nisab} onChange={(e) => setEdit({ ...edit, nisab: e.target.value })} /></label>}
            <label>Zakat already paid or deducted at source<input type="number" min="0" step="0.01" value={edit.credits} onChange={(e) => setEdit({ ...edit, credits: e.target.value })} /></label>
            <label>What was already paid<input maxLength={500} value={edit.credits_note} onChange={(e) => setEdit({ ...edit, credits_note: e.target.value })} /></label>
            <label>Note<input maxLength={2000} value={edit.note} onChange={(e) => setEdit({ ...edit, note: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setEdit(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save and recalculate</button>
          </div>
        </form>
      )}

      <div className="card table-wrap" aria-live="polite">
        <h2>Zakat base</h2>
        <table>
          <tbody>
            {calc.lines.map((l) => (
              <LineRows key={l.key} line={l} cur={cur} draft={draft} person={person}
                onEdit={(a) => setAdj({ id: a.id, line: l.key, direction: Number(a.amount) < 0 ? 'down' : 'up', amount: String(Math.abs(Number(a.amount))), reason: a.reason })}
                onRemove={removeAdj} />
            ))}
            <tr><td><strong>Zakat base before the floor</strong></td><td className="num"><strong>{money(calc.base_before_floor, cur)}</strong></td></tr>
            {calc.floor_amount !== null && (
              <tr><td>Floor: adjusted net profit {calc.floor_applied ? <strong>(used, the base was lower)</strong> : <span className="muted">(not needed)</span>}</td><td className="num">{money(calc.floor_amount, cur)}</td></tr>
            )}
            <tr><td><strong>Zakat base</strong>{Number(calc.base_before_floor) < 0 && !calc.floor_applied && <span className="muted"> (negative, so no zakat)</span>}</td><td className="num"><strong>{money(calc.zakat_base, cur)}</strong></td></tr>
            {calc.nisab !== null && <tr><td>Nisab {calc.below_nisab ? <strong>(base is below it, so no zakat is due)</strong> : <span className="muted">(base is above it)</span>}</td><td className="num">{money(calc.nisab, cur)}</td></tr>}
            <tr>
              <td>Rate {pct(calc.rate)} <span className="muted">{fullYear
                ? `for a ${calc.period_basis === 'hijri' ? 'Hijri' : 'Gregorian'} year`
                : `pro rata: ${calc.config.rates[calc.period_basis]}% x ${calc.days} / ${calc.config.year_days[calc.period_basis]} days`}</span></td>
              <td className="num">{money(calc.zakat_on_base, cur)}</td>
            </tr>
            {calc.config.ownership_share && Number(calc.share_pct) !== 100 && <tr><td>Saudi and GCC owned share {Number(calc.share_pct)}%</td><td className="num">{money(calc.zakat_share, cur)}</td></tr>}
            {Number(calc.credits) > 0 && <tr><td>Less already paid or deducted at source{calc.credits_note && <span className="muted"> ({calc.credits_note})</span>}</td><td className="num">-{money(calc.credits, cur)}</td></tr>}
            <tr><td><strong>Estimated zakat due</strong></td><td className="num"><strong>{money(calc.zakat_due, cur)}</strong></td></tr>
          </tbody>
        </table>
        {draft && (
          <div className="form-actions">
            <button type="button" disabled={busy} onClick={() => setAdj({ id: null, line: calc.config.lines[0]?.key || 'other', direction: 'up', amount: '', reason: '' })}>Add adjustment</button>
          </div>
        )}
      </div>

      {adj && (
        <form className="card" onSubmit={saveAdj}>
          <h2>{adj.id ? 'Edit adjustment' : 'Add adjustment'}</h2>
          <p className="muted">For items the ledger does not show the way the zakat rules see them, such as provisions to add back or debt due within a year. Every adjustment needs a reason.</p>
          <div className="form-grid">
            <label>Line
              <select value={adj.line} onChange={(e) => setAdj({ ...adj, line: e.target.value })}>
                {lines.map((l) => <option key={l.key} value={l.key}>{l.label}</option>)}
              </select>
            </label>
            <label>Effect on the base
              <select value={adj.direction} onChange={(e) => setAdj({ ...adj, direction: e.target.value as 'up' | 'down' })}>
                <option value="up">Increase the base</option>
                <option value="down">Reduce the base</option>
              </select>
            </label>
            <label>Amount<input required type="number" min="0.01" step="0.01" value={adj.amount} onChange={(e) => setAdj({ ...adj, amount: e.target.value })} /></label>
            <label>Reason<input required minLength={3} maxLength={500} value={adj.reason} onChange={(e) => setAdj({ ...adj, reason: e.target.value })} /></label>
          </div>
          <div className="form-actions">
            <button type="button" onClick={() => setAdj(null)}>Cancel</button>
            <button className="primary" disabled={busy}>Save adjustment</button>
          </div>
        </form>
      )}

      <div className="card">
        <h2>Journal</h2>
        {calc.posted && !calc.entry_reversed ? (
          <>
            <p>Accrual posted as journal entry #{calc.entry_number} on {formatDate(calc.period_end)}: Dr Zakat expense, Cr Zakat payable, {money(calc.zakat_due, cur)}.</p>
            {calc.status === 'final' && <div className="form-actions"><button type="button" disabled={busy} onClick={reverse}>Reverse accrual</button></div>}
          </>
        ) : (
          <>
            <p className="muted">Posting is optional. It books the zakat due on the period end through the journal: Dr Zakat expense, Cr Zakat payable. The accounts come from the settings, or accounts named zakat, or new ones are created. Zakat accounts are left out of the base.</p>
            {calc.lock_date && calc.period_end <= calc.lock_date && <FieldError block>The books are locked through {formatDate(calc.lock_date)}, so the accrual cannot be dated on the period end.</FieldError>}
            <div className="form-actions">
              <button type="button" className="primary" disabled={busy || draft || Number(calc.zakat_due) <= 0 || !overview.can_post} onClick={post}>
                {draft ? 'Make final to post' : Number(calc.zakat_due) <= 0 ? 'Nothing to post' : 'Post accrual'}
              </button>
            </div>
          </>
        )}
      </div>

      {calc.versions.length > 1 && (
        <div className="card table-wrap">
          <h2>Versions of this period</h2>
          <table>
            <thead><tr><th>Version</th><th className="num">Zakat due</th><th>Status</th></tr></thead>
            <tbody>
              {calc.versions.map((v) => (
                <tr key={v.id} {...(v.id === calc.id ? {} : rowOpener(() => onOpen(v.id)))}>
                  <td>{v.version}{v.id === calc.id && <span className="muted"> (this one)</span>}<div className="muted">{person(v.created_by)}, {formatDate(v.created_at)}</div></td>
                  <td className="num">{money(v.zakat_due, v.currency || undefined)}</td>
                  <td><Pill status={v.status} />{v.filing_reference && <div className="muted">{v.filing_reference}</div>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {calc.config.notes && calc.config.notes.length > 0 && (
        <div className="card">
          <h2>About this method</h2>
          <ul className="muted">{calc.config.notes.map((n) => <li key={n}>{n}</li>)}</ul>
        </div>
      )}

      {filing && (
        <Modal title="Record as filed" onClose={() => setFiling(null)}>
          <form onSubmit={(e) => { e.preventDefault(); setStatus('filed', { p_filed_on: filing.date, p_reference: filing.reference }); }}>
            <div className="form-grid">
              <label>Filed on<input required type="date" max={today()} value={filing.date} onChange={(e) => setFiling({ ...filing, date: e.target.value })} /></label>
              <label>Filing reference<input required maxLength={120} value={filing.reference} onChange={(e) => setFiling({ ...filing, reference: e.target.value })} /></label>
            </div>
            <p className="muted">A filed calculation is locked. To amend it, start a new version.</p>
            <div className="form-actions">
              <button type="button" onClick={() => setFiling(null)}>Cancel</button>
              <button className="primary" disabled={busy}>Record as filed</button>
            </div>
          </form>
        </Modal>
      )}
    </>
  );
}

function LineRows({ line, cur, draft, person, onEdit, onRemove }: {
  line: Line; cur: string | undefined; draft: boolean; person: (id: string | null) => string;
  onEdit: (a: Adjustment) => void; onRemove: (a: Adjustment) => void;
}) {
  return (
    <>
      <tr>
        <td>
          <strong>{line.label}</strong> <span className="muted">{line.key === 'other' ? '' : line.treatment === 'deduct' ? 'deduct' : 'add'}</span>
          {line.help && <div className="muted">{line.help}</div>}
          {line.sources.length > 0 ? (
            <details>
              <summary className="muted">{line.sources.length} source {line.sources.length === 1 ? 'account' : 'accounts'}: {money(line.ledger_total, cur)}</summary>
              <table className={styles.mini}>
                <tbody>
                  {line.sources.map((s) => (
                    <tr key={s.account_id || s.name}>
                      <td>{s.code ? `${s.code} ${s.name}` : <em>{s.name}</em>} <span className="muted">{s.treatment === 'deduct' ? 'deducted' : 'added'}</span></td>
                      <td className="num">{money(s.signed, cur)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </details>
          ) : line.key !== 'other' && <div className="muted">No accounts with a balance on this line.</div>}
          {line.adjustments.map((a) => (
            <div key={a.id} className="muted">
              Adjustment {money(a.amount, cur)}: {a.reason} ({person(a.created_by)})
              {draft && <> <button type="button" className="ghost small" onClick={() => onEdit(a)}>Edit</button><button type="button" className="ghost small" onClick={() => onRemove(a)}>Remove</button></>}
            </div>
          ))}
        </td>
        <td className="num">{money(line.total, cur)}</td>
      </tr>
    </>
  );
}
