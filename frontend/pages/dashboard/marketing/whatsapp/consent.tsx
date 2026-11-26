import { ChangeEvent, FormEvent, useCallback, useEffect, useState } from 'react';
import { PageHead, Facts, rowOpener } from '@/components/AccountingKit';
import ErrorNotice from '@/components/ErrorNotice';
import AppShell, { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import MarketingNav from '@/components/MarketingNav';
import Segmented from '@/components/ui/Segmented';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { WhatsAppTabs, whenText } from '@/components/WhatsAppParts';
import { parseCsv } from '@/lib/csv';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';
import m from '@/styles/marketing.module.css';
import { confirmDialog } from '@/components/ConfirmDialog';

export default function WhatsAppConsent() {
  return <AppShell><ConsentApp /></AppShell>;
}

type Row = { phone: string; name: string | null; status: string; source: string; changed_at: string };
type ImportResult = { created: number; updated: number; invalid: number; invalid_rows: { row: number; value: string }[]; opt_outs_kept: number };

const LABEL: Record<string, { text: string; badge: string }> = {
  opted_in: { text: 'Opted in', badge: 'paid' },
  opted_out: { text: 'Opted out', badge: 'failed' },
  unknown: { text: 'No answer', badge: 'waiting' }
};
const SOURCE: Record<string, string> = { 'whatsapp-stop': 'Replied STOP', manual: 'Added by hand', 'manual-reconfirmed': 'Agreed again', import: 'Imported' };

function ConsentApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rows, setRows] = useState<Row[] | null>(null);
  const [status, setStatus] = useState('');
  const [search, setSearch] = useState('');
  const [error, setError] = useState('');
  const [adding, setAdding] = useState(false);
  const [peek, setPeek] = useState<any>(null);
  const [result, setResult] = useState<ImportResult | null>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    // Every status comes back so each filter can show its count; the status filter is applied below.
    try { setRows(await rpc<Row[]>('marketing', 'wa_list_consents', { p_status: null, p_search: search || null })); setError(''); } catch (err: any) { setError(err.message); }
  }, [search]);
  const shown = rows ? rows.filter((r) => !status || r.status === status) : null;
  const countOf = (v: string) => (rows || []).filter((r) => !v || r.status === v).length;
  useEffect(() => { const t = setTimeout(load, 250); return () => clearTimeout(t); }, [load]);

  const importFile = (e: ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = '';
    if (!file) return;
    run(async () => {
      try {
        const table = parseCsv((await file.text()).replace(/^﻿/, ''));
        const header = (table[0] || []).map((h) => h.trim().toLowerCase());
        const at = (names: string[]) => header.findIndex((h) => names.includes(h));
        const phone = at(['phone', 'mobile', 'whatsapp', 'phone number']);
        if (phone < 0) throw new Error('The file needs a "phone" column.');
        const name = at(['name', 'full name']);
        const consent = at(['consent', 'opted in', 'whatsapp consent']);
        const body = table.slice(1).map((r) => ({ phone: r[phone] || '', name: name >= 0 ? r[name] : '', consent: consent >= 0 ? r[consent] : '' }));
        if (body.length > 10000) throw new Error('The file has more than 10,000 rows.');
        const res = await rpc<ImportResult>('marketing', 'wa_import_consents', { p_rows: body, p_source: 'import' });
        setResult(res);
        load();
      } catch (err: any) { toast.error('The import didn’t work', { detail: err.message }); }
    });
  };

  const optOut = (r: Row) => run(async () => {
    if (!(await confirmDialog(`Opt out ${r.name || r.phone}? They won’t get WhatsApp campaigns. Only an owner or admin can undo this.`))) return;
    try { await rpc('marketing', 'wa_set_consent', { p_phone: r.phone, p_status: 'opted_out' }); toast.success('Opted out', { detail: 'They won’t get WhatsApp campaigns.' }); load(); }
    catch (err: any) { toast.error('Couldn’t change it', { detail: err.message }); }
  });

  const head = (
    <PageHead title="WhatsApp consent" line="Campaigns only go to numbers that agreed to WhatsApp messages. A STOP reply opts a number out straight away, and an import never undoes an opt-out.">
      {canEdit && <>
        <label className="button" style={{ cursor: busy ? 'wait' : 'pointer' }} aria-busy={busy || undefined}>{busy ? 'Importing…' : 'Import CSV'}<input type="file" accept=".csv,text/csv" hidden onChange={importFile} disabled={busy} /></label>
        <button className="primary" onClick={() => setAdding(true)}>Add number</button>
      </>}
    </PageHead>
  );

  return (
    <div className="stack">
      <MarketingNav />
      <WhatsAppTabs />
      {head}
      <p className="muted small">CSV columns: <code>phone</code>, and optionally <code>name</code> and <code>consent</code> (yes or no). Numbers without a country code use the calling code from Connection.</p>
      {shown && <p className="sr-only" role="status" aria-live="polite">{shown.length} {shown.length === 1 ? 'number' : 'numbers'} shown</p>}
      {rows && countOf('unknown') > 0 && (
        <section className="card" aria-labelledby="wc-next">
          <h2 id="wc-next" className={m.title}>Needs your attention</h2>
          <ul className={m.attention}>
            <li><span><span className="badge warn">No answer</span> {countOf('unknown')} {countOf('unknown') === 1 ? 'number hasn’t' : 'numbers haven’t'} said yes or no, so they get no campaigns. Ask them, then import their answers.</span>
              <button type="button" className="ghost" onClick={() => setStatus('unknown')}>Show them</button></li>
          </ul>
        </section>
      )}
      {result && (
        <p className="notice" role="status" aria-live="polite">
          {result.created} added, {result.updated} updated{result.invalid ? `, ${result.invalid} skipped as not valid numbers` : ''}.
          {result.opt_outs_kept > 0 && ` ${result.opt_outs_kept} had opted out before and stay opted out.`}
          {result.invalid_rows.length > 0 && <span className="small"> Rows: {result.invalid_rows.map((r) => `${r.row + 1} (${r.value || 'blank'})`).join(', ')}</span>}
        </p>
      )}
      <div className={m.toolbar}>
        <input type="search" aria-label="Search by number or name" placeholder="Search by number or name" value={search} onChange={(e) => setSearch(e.target.value)} />
        <Segmented label="Filter by consent" value={status} onChange={setStatus} options={[
          { value: '', label: `Everyone ${countOf('')}` }, { value: 'opted_in', label: `Opted in ${countOf('opted_in')}` },
          { value: 'opted_out', label: `Opted out ${countOf('opted_out')}` }, { value: 'unknown', label: `No answer ${countOf('unknown')}` }]} />
      </div>
      {error ? <ErrorNotice title="Consent didn’t load" message={error} onRetry={load} />
        : !shown ? <div aria-busy="true"><SkeletonTable rows={5} columns={4} /></div>
        : shown.length === 0 ? <div className="card">{search || status
          ? <EmptyState compact icon="inbox" title="Nobody matches" action={{ label: 'Clear filters', onClick: () => { setSearch(''); setStatus(''); } }} />
          : <EmptyState icon="inbox" title="No numbers here" line="Import a CSV of people who agreed to WhatsApp messages, or add one by hand." action={canEdit ? { label: 'Add number', onClick: () => setAdding(true) } : undefined} />}</div>
        : (
          <div className="card table-wrap">
            <table>
              <caption className="sr-only">WhatsApp consent by number</caption>
              <thead><tr><th scope="col">Number</th><th scope="col">Status</th><th scope="col" className={m.hideSm}>How</th><th scope="col" className={m.hideSm}>When</th><th scope="col"><span className="sr-only">Actions</span></th></tr></thead>
              <tbody>
                {shown.map((r) => {
                  const l = LABEL[r.status] || LABEL.unknown;
                  return (
                    <tr key={r.phone} {...rowOpener(() => setPeek(r))} tabIndex={0} aria-label={`Open ${r.name || r.phone}`} onKeyDown={(e) => { if (e.target === e.currentTarget && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); setPeek(r); } }}>
                      <td>{r.phone}<div className="muted small">{r.name || ''}</div></td>
                      <td><span className={`badge ${l.badge}`}>{l.text}</span></td>
                      <td className={m.hideSm}>{SOURCE[r.source] || r.source}</td>
                      <td className={m.hideSm}>{whenText(r.changed_at)}</td>
                      <td className="num">{canEdit && r.status !== 'opted_out' && <button className="small" onClick={(e) => { e.stopPropagation(); optOut(r); }} disabled={busy} aria-label={`Opt out ${r.name || r.phone}`}>Opt out</button>}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
            <Drawer open={!!peek} title={peek?.phone} subtitle={peek?.name} onClose={() => setPeek(null)}
              footer={peek && canEdit && peek.status !== 'opted_out' ? <button onClick={() => { optOut(peek); setPeek(null); }} disabled={busy}>Opt out</button> : undefined}>
              {peek && <Facts items={[
                ['Status', (LABEL[peek.status] || LABEL.unknown).text],
                ['How', SOURCE[peek.source] || peek.source],
                ['When', whenText(peek.changed_at)],
              ]} />}
            </Drawer>
            {rows.length >= 500 && <p className="muted small">Showing the latest 500. Search to find others.</p>}
          </div>
        )}
      {adding && <AddNumber admin={account?.isManager === true} onClose={() => setAdding(false)} onSaved={() => { setAdding(false); load(); }} />}
    </div>
  );
}

function AddNumber({ admin, onClose, onSaved }: { admin: boolean; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ phone: '', name: '', status: 'opted_in' });
  const [problem, setProblem] = useState('');
  const { busy, run } = useSubmit();
  const submit = (e: FormEvent) => {
    e.preventDefault();
    run(async () => {
      try {
        await rpc('marketing', 'wa_set_consent', { p_phone: form.phone, p_status: form.status, p_name: form.name || null });
        toast.success('Saved');
        onSaved();
      } catch (err: any) { setProblem(err.message); }
    });
  };
  return (
    <Modal title="Add a number" onClose={onClose}>
      <form onSubmit={submit}>
        <fieldset className={m.fields} disabled={busy}>
          <label>Phone<input type="tel" inputMode="tel" autoComplete="tel" value={form.phone} required placeholder="+44 7700 900123" onChange={(e) => setForm({ ...form, phone: e.target.value })} /></label>
          <label>Name<input value={form.name} maxLength={200} onChange={(e) => setForm({ ...form, name: e.target.value })} /></label>
          <label>Status
            <select value={form.status} onChange={(e) => setForm({ ...form, status: e.target.value })}>
              <option value="opted_in">Agreed to WhatsApp messages</option>
              <option value="opted_out">Doesn’t want WhatsApp messages</option>
            </select>
            <span className={m.hint}>Only record a yes when the person actually agreed.{admin ? ' If they opted out before, saving a yes records that they agreed again.' : ' If they opted out before, only an owner or admin can change it back.'}</span>
          </label>
        </fieldset>
        {problem && <div role="alert"><ErrorNotice message={problem} /></div>}
        <div className="form-actions"><button type="button" onClick={onClose}>Cancel</button><button className="primary" disabled={busy} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save'}</button></div>
      </form>
    </Modal>
  );
}
