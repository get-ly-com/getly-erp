import { FormEvent, useCallback, useEffect, useRef, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import SpendNav from '@/components/SpendNav';
import ReceiptReader, { ReceiptFields } from '@/components/ReceiptReader';
import { toast } from '@/components/Toast';
import { formatDate, money } from '@/lib/api';
import { currentTenantId, rpc } from '@/lib/db';
import { getSupabase } from '@/lib/supabase';
import useSubmit from '@/lib/useSubmit';

// Receipts: drop or snap a receipt, check what was read, and it is matched to its card charge by amount, date and
// merchant name. One clear match links itself; otherwise the closest charges are offered to pick from.

type Txn = { id?: string; txn_id?: string; merchant: string; txn_date: string; amount: number; card: string; last4: string | null; score?: number };
type Receipt = {
  id: string; file_path: string; file_name: string | null; vendor: string | null; date: string | null; total: number | null;
  currency: string | null; tax: number | null; read_by: 'ai' | 'manual'; status: 'unmatched' | 'matched' | 'ignored';
  matched_by: 'auto' | 'person' | null; match_score: number | null; suggestions: Txn[]; txn: Txn | null; created_at: string;
};
type Overview = { receipts: Receipt[]; missing: Txn[]; ai: { on: boolean } };
type Draft = { vendor: string; date: string; total: string; currency: string; tax: string; read_by: 'ai' | 'manual' };

const EMPTY: Draft = { vendor: '', date: '', total: '', currency: '', tax: '', read_by: 'manual' };
const TYPES = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf'];
const amt = (v: number | null, c?: string | null) => { if (v === null) return '—'; try { return money(v, c || undefined); } catch { return `${v} ${c || ''}`; } };
const cardOf = (t: Txn) => `${t.card}${t.last4 ? ` ·${t.last4}` : ''}`;

export default function SpendReceipts() {
  return <AppShell><Receipts /></AppShell>;
}

function Receipts() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [file, setFile] = useState<File | null>(null);
  const [draft, setDraft] = useState<Draft>(EMPTY);
  const [editing, setEditing] = useState<Receipt | null>(null);
  const [tab, setTab] = useState<'unmatched' | 'matched' | 'missing' | 'ignored'>('unmatched');
  const picker = useRef<HTMLInputElement>(null);
  const { busy, run } = useSubmit();

  const load = useCallback(async () => {
    try { setData(await rpc<Overview>('spend', 'receipts_overview')); } catch (e: any) { setError(e.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  const choose = (f: File | null | undefined) => {
    if (picker.current) picker.current.value = '';
    if (!f) return;
    if (!TYPES.includes(f.type)) { setError('Choose a JPEG, PNG, WebP or PDF receipt.'); return; }
    if (f.size > 10_000_000) { setError('That file is over 10 MB. Try a smaller photo.'); return; }
    setError(''); setFile(f); setDraft(EMPTY);
  };
  const onRead = (fields: ReceiptFields, f: File) => {
    setFile(f);
    setDraft({ vendor: fields.vendor || '', date: fields.date || '', total: fields.total === null ? '' : String(fields.total),
      currency: fields.currency || '', tax: fields.tax === null ? '' : String(fields.tax), read_by: 'ai' });
  };

  const view = async (r: Receipt) => {
    const { data: signed, error: e } = await getSupabase().storage.from('spend-receipts').createSignedUrl(r.file_path, 300);
    if (e || !signed) { toast.error('The receipt file couldn’t be opened'); return; }
    window.open(signed.signedUrl, '_blank', 'noopener');
  };

  const say = (out: any) => {
    if (out?.status === 'matched') toast.success(`Matched to ${out.txn?.merchant || 'its card charge'}`);
    else if (out?.suggestions?.length) toast.success(`Saved. ${out.suggestions.length} possible card charge${out.suggestions.length > 1 ? 's' : ''} to choose from`);
    else toast.success('Saved. It will match when the card charge comes in');
  };

  const save = (event: FormEvent) => {
    event.preventDefault();
    if (!file) return;
    return run(async () => {
      try {
        const tenant = await currentTenantId();
        const ext = (file.name.split('.').pop() || 'jpg').toLowerCase().replace(/[^a-z0-9]/g, '').slice(0, 5) || 'jpg';
        const path = `${tenant}/${new Date().toISOString().slice(0, 7)}/${crypto.randomUUID()}.${ext}`;
        const { error: up } = await getSupabase().storage.from('spend-receipts').upload(path, file, { contentType: file.type });
        if (up) throw new Error(up.message || 'The receipt couldn’t be uploaded');
        const out = await rpc('spend', 'receipt_add', { p_data: { ...draft, file_path: path, file_name: file.name } });
        say(out);
        setFile(null); setDraft(EMPTY);
        await load();
      } catch (e: any) { setError(e.message); }
    });
  };

  const fix = (event: FormEvent) => {
    event.preventDefault();
    if (!editing) return;
    return run(async () => {
      try {
        say(await rpc('spend', 'receipt_update', { p_receipt: editing.id, p_data: draft }));
        setEditing(null); setDraft(EMPTY); await load();
      } catch (e: any) { setError(e.message); }
    });
  };

  const act = (fn: string, args: Record<string, unknown>, done: string) => run(async () => {
    try { await rpc('spend', fn, args); toast.success(done); await load(); } catch (e: any) { setError(e.message); }
  });

  const receipts = data?.receipts || [];
  const lists = {
    unmatched: receipts.filter((r) => r.status === 'unmatched'),
    matched: receipts.filter((r) => r.status === 'matched'),
    ignored: receipts.filter((r) => r.status === 'ignored')
  };

  const fields = (
    <div style={{ display: 'grid', gap: 10, gridTemplateColumns: 'repeat(auto-fit, minmax(150px, 1fr))' }}>
      <label>Merchant<input value={draft.vendor} maxLength={160} onChange={(e) => setDraft({ ...draft, vendor: e.target.value })} /></label>
      <label>Date<input type="date" value={draft.date} onChange={(e) => setDraft({ ...draft, date: e.target.value })} /></label>
      <label>Total<input type="number" min="0.01" step="0.01" required value={draft.total} onChange={(e) => setDraft({ ...draft, total: e.target.value })} /></label>
      <label>Currency<input value={draft.currency} maxLength={3} placeholder="USD" onChange={(e) => setDraft({ ...draft, currency: e.target.value.toUpperCase() })} /></label>
      <label>Tax<input type="number" min="0" step="0.01" value={draft.tax} onChange={(e) => setDraft({ ...draft, tax: e.target.value })} /></label>
    </div>
  );

  const row = (r: Receipt) => (
    <tr key={r.id}>
      <td><button type="button" className="link" onClick={() => view(r)}>{r.vendor || r.file_name || 'Receipt'}</button>
        <div className="muted small">{r.read_by === 'ai' ? 'Read by AI' : 'Typed in'} · added {formatDate(r.created_at)}</div></td>
      <td>{r.date ? formatDate(r.date) : '—'}</td>
      <td className="num">{amt(r.total, r.currency)}{r.tax ? <div className="muted small">tax {amt(r.tax, r.currency)}</div> : null}</td>
      <td>
        {r.status === 'matched' && r.txn && <>
          <span className="badge paid">{r.matched_by === 'auto' ? 'Matched automatically' : 'Matched'}</span>
          <div className="small">{r.txn.merchant} · {formatDate(r.txn.txn_date)} · {amt(r.txn.amount)} · {cardOf(r.txn)}</div>
        </>}
        {r.status === 'unmatched' && (r.suggestions.length
          ? <div style={{ display: 'grid', gap: 4 }}>
              <span className="muted small">Is it one of these?</span>
              {r.suggestions.map((s) => (
                <button key={s.txn_id} type="button" className="ghost small" disabled={busy} style={{ textAlign: 'left' }}
                  onClick={() => act('receipt_link', { p_receipt: r.id, p_txn: s.txn_id }, 'Receipt matched')}>
                  {s.merchant} · {formatDate(s.txn_date)} · {amt(s.amount)} · {cardOf(s)}
                </button>
              ))}
            </div>
          : <span className="muted small">No card charge with this amount near this date yet. It will match itself when one comes in.</span>)}
        {r.status === 'ignored' && <span className="muted small">Not a card receipt</span>}
      </td>
      <td style={{ whiteSpace: 'nowrap' }}>
        {r.status === 'matched' && <button type="button" className="ghost small" disabled={busy} onClick={() => act('receipt_link', { p_receipt: r.id, p_txn: null }, 'Receipt unlinked')}>Unlink</button>}
        {r.status === 'unmatched' && <>
          <button type="button" className="ghost small" disabled={busy} onClick={() => { setEditing(r); setDraft({ vendor: r.vendor || '', date: r.date || '', total: r.total === null ? '' : String(r.total), currency: r.currency || '', tax: r.tax === null ? '' : String(r.tax), read_by: r.read_by }); }}>Fix details</button>
          <button type="button" className="ghost small" disabled={busy} onClick={() => act('receipt_ignore', { p_receipt: r.id, p_ignore: true }, 'Set aside')}>Not a card receipt</button>
        </>}
        {r.status === 'ignored' && <button type="button" className="ghost small" disabled={busy} onClick={() => act('receipt_ignore', { p_receipt: r.id, p_ignore: false }, 'Back in the list')}>Put back</button>}
      </td>
    </tr>
  );

  const table = (list: Receipt[], empty: string) => list.length
    ? <div className="table-wrap"><table><thead><tr><th>Receipt</th><th>Date</th><th className="num">Total</th><th>Card charge</th><th /></tr></thead><tbody>{list.map(row)}</tbody></table></div>
    : <EmptyState title={empty} />;

  return (
    <>
      <header className="page-head"><div><h1>Receipts</h1><p className="muted">Add a receipt and it’s matched to its card charge by amount, date and merchant.</p></div></header>
      <SpendNav />
      {error && <ErrorNotice message={error} />}

      <section className="card" style={{ marginBottom: 16 }}>
        <h2 style={{ marginTop: 0 }}>Add a receipt</h2>
        {data?.ai.on
          ? <ReceiptReader onRead={onRead} />
          : <p className="muted small">Type the details in below. To have photos read for you, turn AI on in Settings → AI.</p>}
        <input ref={picker} type="file" accept={TYPES.join(',')} hidden onChange={(e) => choose(e.target.files?.[0])} />
        <form onSubmit={save} style={{ display: 'grid', gap: 10 }}>
          <div style={{ display: 'flex', gap: 8, alignItems: 'center', flexWrap: 'wrap' }}>
            <button type="button" className="ghost" onClick={() => picker.current?.click()}>{file ? 'Choose a different file' : 'Choose the receipt file'}</button>
            {file && <span className="small">{file.name}</span>}
          </div>
          {file && fields}
          {file && <div><button type="submit" className="primary" disabled={busy || !draft.total} aria-busy={busy || undefined}>{busy ? 'Saving…' : 'Save and match'}</button></div>}
        </form>
      </section>

      {editing && (
        <section className="card" style={{ marginBottom: 16 }}>
          <h2 style={{ marginTop: 0 }}>Fix {editing.vendor || 'receipt'} details</h2>
          <form onSubmit={fix} style={{ display: 'grid', gap: 10 }}>
            {fields}
            <div style={{ display: 'flex', gap: 8 }}>
              <button type="submit" className="primary" disabled={busy || !draft.total}>Save and match again</button>
              <button type="button" className="ghost" onClick={() => { setEditing(null); setDraft(EMPTY); }}>Cancel</button>
            </div>
          </form>
        </section>
      )}

      <div className="subnav" role="tablist" aria-label="Receipt lists">
        {([['unmatched', `To match (${lists.unmatched.length})`], ['matched', `Matched (${lists.matched.length})`],
           ['missing', `Charges without a receipt (${data?.missing.length || 0})`], ['ignored', `Set aside (${lists.ignored.length})`]] as const).map(([k, label]) => (
          <button key={k} type="button" role="tab" aria-selected={tab === k} className={tab === k ? 'active' : ''} onClick={() => setTab(k)}>{label}</button>
        ))}
      </div>

      {!data ? <SkeletonTable /> : tab === 'missing'
        ? (data.missing.length
            ? <div className="table-wrap"><table><thead><tr><th>Merchant</th><th>Date</th><th className="num">Amount</th><th>Card</th></tr></thead>
                <tbody>{data.missing.map((t) => <tr key={t.id}><td>{t.merchant}</td><td>{formatDate(t.txn_date)}</td><td className="num">{amt(t.amount)}</td><td>{cardOf(t)}</td></tr>)}</tbody></table></div>
            : <EmptyState title="Every card charge has its receipt" />)
        : table(lists[tab], tab === 'unmatched' ? 'Nothing waiting to be matched' : tab === 'matched' ? 'No matched receipts yet' : 'Nothing set aside')}
    </>
  );
}
