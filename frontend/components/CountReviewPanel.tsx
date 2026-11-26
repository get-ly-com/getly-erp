import Link from 'next/link';
import { useEffect, useState } from 'react';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { money } from '@/lib/api';
import { currentTenantId } from '@/lib/db';
import { countRpc } from '@/lib/stockCountOffline';

type Line = { item_id: string; name: string; sku: string; counted: number | null; on_hand: number; avg_cost: number | string | null };
type Review = {
  blind: boolean; sections: string[]; manager: boolean; recounts: string[];
  tallies: { item_id: string; entries: number; sections: string[]; people: string[] }[];
  unknown: { barcode: string; counted: number; sections: string[] }[];
};

// The manager's side of a phone count: blind count and sections, barcodes phones couldn't match,
// the differences by value with recount, and who counted what. Posting stays on the count sheet.
export default function CountReviewPanel({ countId, open, lines, onChanged }: { countId: string; open: boolean; lines: Line[]; onChanged: () => Promise<void> | void }) {
  const [tenant, setTenant] = useState('');
  const [review, setReview] = useState<Review | null>(null);
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const [sections, setSections] = useState('');
  const [picked, setPicked] = useState<Record<string, boolean>>({});
  const [linkTo, setLinkTo] = useState<Record<string, string>>({});

  const load = async (t = tenant) => {
    if (!t) return;
    try {
      const data = await countRpc<Review>('count_review', { p_tenant: t, p_count: countId });
      setReview(data);
      setSections((data.sections || []).join(', '));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => {
    currentTenantId().then((t) => { setTenant(t); load(t); }).catch((err) => setError(err.message));
  }, [countId]);

  const act = async (work: () => Promise<void>, done: string) => {
    setBusy(true);
    try {
      await work();
      toast.success(done);
      await load();
      await onChanged();
    } catch (err: any) {
      toast.error('That did not go through', { detail: err.message });
    } finally {
      setBusy(false);
    }
  };

  if (!review) return error ? <ErrorNotice title="Could not load the phone counts" message={error} /> : null;

  const tallyOf = new Map(review.tallies.map((t) => [t.item_id, t]));
  const recounting = new Set(review.recounts);
  const variances = lines
    .filter((l) => l.counted !== null && l.counted !== undefined && l.counted !== l.on_hand)
    .map((l) => ({ ...l, diff: (l.counted as number) - l.on_hand, value: ((l.counted as number) - l.on_hand) * Number(l.avg_cost || 0) }))
    .sort((a, b) => Math.abs(b.value) - Math.abs(a.value));
  const gain = variances.filter((v) => v.value > 0).reduce((n, v) => n + v.value, 0);
  const loss = variances.filter((v) => v.value < 0).reduce((n, v) => n + v.value, 0);
  const chosen = Object.keys(picked).filter((k) => picked[k]);
  const manager = review.manager;

  return (
    <section className="card stack" aria-label="Phone counts and review" style={{ gap: 14 }}>
      <div style={{ display: 'flex', justifyContent: 'space-between', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
        <h2 style={{ margin: 0, fontSize: 'var(--text-lg)' }}>Phone counting and review</h2>
        {open && <Link className="button primary" href={`/dashboard/inventory/counts/scan?count=${countId}`}>Count on a phone</Link>}
      </div>
      <ErrorNotice message={error} />

      {open && manager && (
        <div className="stack" style={{ gap: 8 }}>
          <label style={{ display: 'flex', gap: 8, alignItems: 'center' }}>
            <input type="checkbox" checked={review.blind} disabled={busy} style={{ width: 20, height: 20 }}
              onChange={(e) => act(() => countRpc('count_options', { p_tenant: tenant, p_count: countId, p_blind: e.target.checked, p_sections: null }),
                e.target.checked ? 'Blind count on: counters no longer see expected quantities' : 'Blind count off')} />
            Blind count (counters don&apos;t see how many there should be)
          </label>
          <form style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }} onSubmit={(e) => {
            e.preventDefault();
            act(() => countRpc('count_options', { p_tenant: tenant, p_count: countId, p_blind: null, p_sections: sections.split(',').map((s) => s.trim()).filter(Boolean) }), 'Sections saved');
          }}>
            <input value={sections} onChange={(e) => setSections(e.target.value)} placeholder="Sections, e.g. Aisle 1, Aisle 2, Back room" aria-label="Sections, separated by commas" style={{ flex: 1, minWidth: 200 }} />
            <button disabled={busy}>Save sections</button>
          </form>
        </div>
      )}

      {review.unknown.length > 0 && (
        <div className="stack" style={{ gap: 6 }}>
          <strong>Barcodes phones couldn&apos;t match ({review.unknown.length})</strong>
          <span className="muted small">Link each to its item. The barcode is saved on the item and its tally counts for it.</span>
          {review.unknown.map((u) => (
            <div key={u.barcode} style={{ display: 'flex', gap: 8, flexWrap: 'wrap', alignItems: 'center' }}>
              <span style={{ minWidth: 140 }}><code>{u.barcode}</code> · {u.counted} counted{u.sections.length ? ` in ${u.sections.join(', ')}` : ''}</span>
              {open && (
                <>
                  <select aria-label={`Item for barcode ${u.barcode}`} value={linkTo[u.barcode] || ''} onChange={(e) => setLinkTo({ ...linkTo, [u.barcode]: e.target.value })} style={{ flex: 1, minWidth: 180 }}>
                    <option value="">Choose the item…</option>
                    {[...lines].sort((a, b) => a.name.localeCompare(b.name)).map((l) => <option key={l.item_id} value={l.item_id}>{l.name} ({l.sku})</option>)}
                  </select>
                  <button type="button" disabled={busy || !linkTo[u.barcode]}
                    onClick={() => act(() => countRpc('count_link_barcode', { p_tenant: tenant, p_count: countId, p_barcode: u.barcode, p_item: linkTo[u.barcode] }), `Barcode ${u.barcode} linked`)}>Link</button>
                </>
              )}
            </div>
          ))}
        </div>
      )}

      <div className="stack" style={{ gap: 6 }}>
        <div style={{ display: 'flex', justifyContent: 'space-between', flexWrap: 'wrap', gap: 8, alignItems: 'center' }}>
          <strong>Differences by value</strong>
          <span className="muted small">Over {money(gain)} · short {money(loss)} · net {money(gain + loss)}</span>
        </div>
        {recounting.size > 0 && <p className="muted small" style={{ margin: 0 }}>{recounting.size} {recounting.size === 1 ? 'item is' : 'items are'} waiting for a recount.</p>}
        {variances.length === 0 ? <p className="muted small" style={{ margin: 0 }}>No differences among counted items.</p> : (
          <div className="table-wrap">
            <table>
              <thead><tr>{open && manager && <th aria-label="Pick for recount" />}<th>Item</th><th className="num">On hand</th><th className="num">Counted</th><th className="num">Difference</th><th className="num">Value</th></tr></thead>
              <tbody>
                {variances.map((v) => {
                  const t = tallyOf.get(v.item_id);
                  return (
                    <tr key={v.item_id}>
                      {open && manager && <td><input type="checkbox" aria-label={`Recount ${v.name}`} checked={!!picked[v.item_id]} onChange={(e) => setPicked({ ...picked, [v.item_id]: e.target.checked })} style={{ width: 20, height: 20 }} /></td>}
                      <td className="wrap">{v.name}{t && <div className="muted small">{t.entries} {t.entries === 1 ? 'tally' : 'tallies'}{t.sections.length ? ` · ${t.sections.join(', ')}` : ''}{t.people.length ? ` · ${t.people.join(', ')}` : ''}</div>}</td>
                      <td className="num">{v.on_hand}</td>
                      <td className="num">{v.counted}</td>
                      <td className="num">{v.diff > 0 ? `+${v.diff}` : v.diff}</td>
                      <td className="num">{money(v.value)}</td>
                    </tr>
                  );
                })}
              </tbody>
            </table>
          </div>
        )}
        {open && manager && variances.length > 0 && (
          <div>
            <button type="button" disabled={busy || chosen.length === 0}
              onClick={() => act(async () => { await countRpc('count_recount', { p_tenant: tenant, p_count: countId, p_items: chosen }); setPicked({}); },
                `${chosen.length} ${chosen.length === 1 ? 'item' : 'items'} sent back for a recount`)}>
              Recount {chosen.length || ''} selected
            </button>
            <span className="muted small" style={{ marginLeft: 8 }}>Clears the count for those items; phones show them to count again.</span>
          </div>
        )}
      </div>
    </section>
  );
}
