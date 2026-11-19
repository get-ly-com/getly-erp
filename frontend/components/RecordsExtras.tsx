import { useMemo, useState } from 'react';
import { toast } from '@/components/Toast';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';
import { nest, parsePieces } from '@/lib/nesting';
import useSubmit from '@/lib/useSubmit';

// Lays a cutting list's pieces onto stock bars and shows the offcuts
export function NestingPanel({ record }: { record: any }) {
  const [stock, setStock] = useState<number>(Number(record.data?.stock_length) || 6000);
  const [kerf, setKerf] = useState(3);
  const pieces = useMemo(() => parsePieces(record.data?.pieces || ''), [record.data?.pieces]);
  const result = useMemo(() => (stock > 0 ? nest(pieces, stock, kerf) : null), [pieces, stock, kerf]);
  if (!pieces.length) return <p className="muted small">Write pieces as “2400 x 3”, one per line, to work out the bars needed.</p>;
  return (
    <div className="stack">
      <h3>Bars needed</h3>
      <div style={{ display: 'flex', gap: 8 }}>
        <label className="field">Stock length (mm)<input type="number" min="1" value={stock} onChange={(e) => setStock(Number(e.target.value))} /></label>
        <label className="field">Saw kerf (mm)<input type="number" min="0" value={kerf} onChange={(e) => setKerf(Number(e.target.value))} /></label>
      </div>
      {result && (
        <>
          <p><strong>{result.bars.length} bars</strong> of {stock} mm for {result.pieces} pieces · offcut waste {result.wastePct.toFixed(1)}%</p>
          {result.tooLong.length > 0 && (
            <p className="error">{result.tooLong.length} piece{result.tooLong.length === 1 ? ' is' : 's are'} longer than the stock: {Array.from(new Set(result.tooLong)).join(', ')} mm</p>
          )}
          <div className="stack" style={{ gap: 6 }}>
            {result.bars.map((bar, n) => (
              <div key={n} style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <span className="muted small" style={{ width: 28 }}>{n + 1}</span>
                <div style={{ display: 'flex', flex: 1, height: 22, background: 'var(--sunken)', borderRadius: 4, overflow: 'hidden' }}
                  title={`${bar.cuts.join(' + ')} mm, offcut ${bar.offcut} mm`}>
                  {bar.cuts.map((c, i) => (
                    <div key={i} style={{ width: `${(c / stock) * 100}%`, background: 'var(--accent)', borderRight: '2px solid var(--surface)', color: '#fff', fontSize: 11, paddingLeft: 3, overflow: 'hidden', whiteSpace: 'nowrap' }}>{c}</div>
                  ))}
                </div>
                <span className="muted small" style={{ width: 70, textAlign: 'right' }}>{bar.offcut} left</span>
              </div>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

// Share a record's photos with the customer by an expiring link
export function SharePanel({ record, onChanged }: { record: any; onChanged: () => void }) {
  const { busy, run } = useSubmit();
  const live = record.share_token && record.share_expires && new Date(record.share_expires) > new Date();
  const url = live && typeof window !== 'undefined' ? `${window.location.origin}/gallery/${record.share_token}` : '';
  const share = (days: number | null) => run(async () => {
    try {
      await rpc('commerce', 'ir_share', { p_id: record.id, p_days: days });
      toast.success(days ? 'Link ready' : 'Link turned off');
      onChanged();
    } catch (err: any) { toast.error('Could not change the link', { detail: err.message }); }
  });
  return (
    <div className="stack">
      <h3>Share with the customer</h3>
      {live ? (
        <>
          <div style={{ display: 'flex', gap: 8 }}>
            <input readOnly value={url} aria-label="Share link" onFocus={(e) => e.target.select()} />
            <button onClick={() => { navigator.clipboard?.writeText(url); toast.success('Link copied'); }}>Copy</button>
          </div>
          <p className="muted small">Works until {formatDate(record.share_expires)}. Shows the title, date and photos only.</p>
          <div className="actions">
            <button className="ghost" disabled={busy} onClick={() => share(30)}>Extend 30 days</button>
            <button className="ghost" disabled={busy} onClick={() => share(null)}>Turn off link</button>
          </div>
        </>
      ) : (
        <div className="actions">
          <button disabled={busy || !(record.photos || []).length} onClick={() => share(30)}>Create a 30-day link</button>
          {!(record.photos || []).length && <span className="muted small">Add photos first.</span>}
        </div>
      )}
    </div>
  );
}
