import { useRouter } from 'next/router';
import { useCallback, useEffect, useMemo, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import InventoryNav, { Attention, SearchBox } from '@/components/InventoryNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import Segmented from '@/components/ui/Segmented';
import { money } from '@/lib/api';
import { code128Problem, code128Svg } from '@/lib/code128';
import { rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import styles from '@/styles/inventory.module.css';

export default function BarcodeLabels() {
  return <AppShell><LabelsApp /></AppShell>;
}

type Item = { id: string; name: string; sku: string | null; barcode: string | null; price: number | null; unit: string; quantity: number; category: string | null };
type Bin = { id: string; code: string; zone: string | null; location: string; location_id: string };
type Data = { items: Item[]; bins: Bin[]; places: { id: string; name: string }[] };
type Source = 'items' | 'bins';
type Symbology = 'code128' | 'qr';
type CodeFrom = 'barcode' | 'sku';

// Sheet sizes (A4) and one roll size for desktop label printers
const SIZES: Record<string, { name: string; w: number; h: number; cols: number; roll?: boolean }> = {
  small: { name: 'Small sheet (38 × 21 mm, 5 across)', w: 38, h: 21, cols: 5 },
  medium: { name: 'Medium sheet (63 × 38 mm, 3 across)', w: 63, h: 38, cols: 3 },
  large: { name: 'Large sheet (99 × 57 mm, 2 across)', w: 99, h: 57, cols: 2 },
  roll: { name: 'Label printer roll (50 × 25 mm)', w: 50, h: 25, cols: 1, roll: true }
};

const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

function codeSvg(code: string, symbology: Symbology): string {
  if (!code) return '';
  try {
    if (symbology === 'qr') {
      const qr = qrSvgPath(code);
      return `<svg viewBox="0 0 ${qr.size} ${qr.size}" xmlns="http://www.w3.org/2000/svg" class="qr" shape-rendering="crispEdges"><rect width="${qr.size}" height="${qr.size}" fill="#fff"/><path d="${qr.path}" fill="#000"/></svg>`;
    }
    return code128Svg(code, { className: 'bars' });
  } catch {
    return '';
  }
}

type Label = { key: string; title: string; sub: string; code: string; price: string };

function LabelsApp() {
  const router = useRouter();
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [source, setSource] = useState<Source>('items');
  const [symbology, setSymbology] = useState<Symbology>('code128');
  const [codeFrom, setCodeFrom] = useState<CodeFrom>('barcode');
  const [size, setSize] = useState('medium');
  const [showPrice, setShowPrice] = useState(false);
  const [place, setPlace] = useState('');
  const [search, setSearch] = useState('');
  const [picked, setPicked] = useState<Record<string, number>>({});

  const load = useCallback(async () => {
    try {
      setData(await rpc<Data>('inventory', 'label_sources'));
      setError('');
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Something went wrong');
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  // ?items=<id>:<count>,<id>:<count> from a transfer or goods in
  useEffect(() => {
    const raw = typeof router.query.items === 'string' ? router.query.items : '';
    if (!raw) return;
    const next: Record<string, number> = {};
    raw.split(',').forEach((part) => {
      const [id, n] = part.split(':');
      if (/^[0-9a-f-]{36}$/i.test(id || '')) next[id] = Math.max(1, Math.min(99, Math.round(Number(n) || 1)));
    });
    setSource('items');
    setPicked(next);
  }, [router.query.items]);

  const itemCode = useCallback((i: Item) => (codeFrom === 'barcode' ? (i.barcode || i.sku || '') : (i.sku || '')), [codeFrom]);

  const q = search.trim().toLowerCase();
  const items = useMemo(() => (data?.items || []).filter((i) => !q || `${i.name} ${i.sku || ''} ${i.barcode || ''} ${i.category || ''}`.toLowerCase().includes(q)).slice(0, 400), [data, q]);
  const bins = useMemo(() => (data?.bins || []).filter((b) => (!place || b.location_id === place) && (!q || `${b.code} ${b.zone || ''} ${b.location}`.toLowerCase().includes(q))), [data, q, place]);
  const shownIds = source === 'items' ? items.map((i) => i.id) : bins.map((b) => b.id);

  const labelFor = useCallback((id: string): Label | null => {
    if (!data) return null;
    const i = data.items.find((x) => x.id === id);
    if (i) return { key: id, title: i.name, sub: [i.sku, i.unit].filter(Boolean).join(' · '), code: itemCode(i), price: showPrice && Number(i.price) > 0 ? money(i.price) : '' };
    const b = data.bins.find((x) => x.id === id);
    if (b) return { key: id, title: b.code, sub: [b.location, b.zone].filter(Boolean).join(' · '), code: b.code, price: '' };
    return null;
  }, [data, itemCode, showPrice]);

  const chosen = Object.entries(picked).filter(([, n]) => n > 0).map(([id, n]) => ({ label: labelFor(id), n })).filter((x) => x.label) as { label: Label; n: number }[];
  const count = chosen.reduce((sum, x) => sum + x.n, 0);
  const unprintable = chosen.filter((x) => !x.label.code || (symbology === 'code128' && code128Problem(x.label.code)));
  const missingCodes = (data?.items || []).filter((i) => !itemCode(i)).length;

  const print = () => {
    const sz = SIZES[size];
    const tiny = sz.h <= 25;
    const cells = chosen.filter((x) => x.label.code).flatMap((x) => Array.from({ length: x.n }, () => x.label)).map((l) => {
      const svg = codeSvg(l.code, symbology);
      return `<div class="label"><div class="title">${esc(l.title)}</div>${l.sub ? `<div class="sub">${esc(l.sub)}</div>` : ''}
        <div class="row"><div class="code">${svg}</div>${l.price ? `<div class="price">${esc(l.price)}</div>` : ''}</div></div>`;
    }).join('');
    const page = sz.roll ? `@page{size:${sz.w}mm ${sz.h}mm;margin:0}` : '@page{size:A4;margin:8mm}';
    const html = `<!doctype html><html><head><meta charset="utf-8"><title>Barcode labels</title><style>
      ${page}body{margin:0;font-family:system-ui,sans-serif;color:#000;background:#fff}
      .sheet{display:grid;grid-template-columns:repeat(${sz.cols},${sz.w}mm);gap:${sz.roll ? 0 : 2}mm}
      .label{box-sizing:border-box;width:${sz.w}mm;height:${sz.h}mm;border:0.2mm dashed #999;padding:1.2mm 2mm;overflow:hidden;display:flex;flex-direction:column;break-inside:avoid;${sz.roll ? 'break-after:page;' : ''}}
      .title{font-size:${tiny ? 7 : 9.5}pt;font-weight:700;line-height:1.15;max-height:2.3em;overflow:hidden}
      .sub{font-size:${tiny ? 5.5 : 7}pt;color:#333;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
      .row{flex:1;display:flex;align-items:flex-end;justify-content:space-between;gap:2mm;min-height:0}
      .code{flex:1;min-width:0;display:flex;align-items:flex-end}
      .code svg.bars{width:100%;max-height:${tiny ? 12 : sz.h >= 50 ? 26 : 18}mm;height:auto;display:block}
      .code svg.qr{height:${tiny ? 13 : sz.h >= 50 ? 30 : 20}mm;width:auto;display:block}
      .price{font-size:${tiny ? 9 : 14}pt;font-weight:800;white-space:nowrap}
      .hint{font-size:7pt;color:#666;margin:0 0 3mm}@media print{.hint{display:none}.label{border-color:${sz.roll ? 'transparent' : '#ccc'}}}
      </style></head><body><p class="hint">${count} labels · Print at 100% scale (no “fit to page”).</p><div class="sheet">${cells}</div></body></html>`;
    const win = window.open('', '_blank', 'width=900,height=700');
    if (!win) { toast.error('The label window was blocked', { detail: 'Allow pop-ups for this site, then try again' }); return; }
    win.document.open(); win.document.write(html); win.document.close(); win.focus();
    win.setTimeout(() => win.print(), 250);
  };

  const setN = (id: string, n: number) => setPicked({ ...picked, [id]: Math.max(0, Math.min(99, Math.round(n) || 0)) });
  const sample = chosen[0]?.label || (shownIds[0] ? labelFor(shownIds[0]) : null);
  const sampleSvg = sample?.code ? codeSvg(sample.code, symbology) : '';

  return (
    <div className={`stack ${styles.screen}`}>
      <PageHead title="Barcode labels" line="Print barcode or QR labels for items and bins on A4 label sheets, plain paper or a label printer. Scanners in goods in, counts and the register read them.">
        {count > 0 && <button type="button" className="primary" onClick={print} disabled={unprintable.length === chosen.length}>Print {count} label{count === 1 ? '' : 's'}</button>}
      </PageHead>
      <InventoryNav />
      <ErrorNotice title="Could not load items and bins" message={error} onRetry={load} />

      {data && (
        <Attention clear="Every item has a code to print." points={[
          source === 'items' && missingCodes > 0 && { label: `${missingCodes} ${missingCodes === 1 ? 'item has' : 'items have'} no ${codeFrom === 'barcode' ? 'barcode or SKU' : 'SKU'}, so no label can be printed for ${missingCodes === 1 ? 'it' : 'them'}.`, href: '/dashboard/inventory', action: 'Add codes' },
          unprintable.length > 0 && { label: `${unprintable.length} picked ${unprintable.length === 1 ? 'label is' : 'labels are'} skipped: the code is missing or has characters a barcode can't hold.` }
        ]} />
      )}

      <section className="card">
        <div className={styles.toolbar}>
          <Segmented label="Labels for" value={source} onChange={(v) => { setSource(v); setSearch(''); }} options={[
            { value: 'items', label: `Items ${data?.items.length ?? ''}`.trim() },
            { value: 'bins', label: `Bins ${data?.bins.length ?? ''}`.trim() }
          ]} />
          <Segmented label="Code" value={symbology} onChange={setSymbology} options={[{ value: 'code128', label: 'Barcode' }, { value: 'qr', label: 'QR code' }]} />
          {source === 'items' && (
            <Segmented label="Encode" value={codeFrom} onChange={setCodeFrom} options={[{ value: 'barcode', label: 'Barcode, else SKU' }, { value: 'sku', label: 'SKU' }]} />
          )}
          <label>Size
            <select value={size} onChange={(e) => setSize(e.target.value)}>{Object.entries(SIZES).map(([k, v]) => <option key={k} value={k}>{v.name}</option>)}</select>
          </label>
          {source === 'items' && <label style={{ flexDirection: 'row', alignItems: 'center', gap: 6 }}><input type="checkbox" checked={showPrice} onChange={(e) => setShowPrice(e.target.checked)} /> Show price</label>}
        </div>

        {sample && (
          <div aria-label="Label preview" style={{ border: '1px dashed var(--border-strong)', borderRadius: 6, padding: 10, maxWidth: 320, margin: '12px 0', background: '#fff', color: '#000' }}>
            <div style={{ fontWeight: 700 }}>{sample.title}</div>
            {sample.sub && <div style={{ fontSize: 12, color: '#333' }}>{sample.sub}</div>}
            <div style={{ display: 'flex', alignItems: 'flex-end', justifyContent: 'space-between', gap: 8, marginTop: 6 }}>
              {sampleSvg ? <div style={{ height: symbology === 'qr' ? 80 : 56, flex: 1, minWidth: 0 }} dangerouslySetInnerHTML={{ __html: sampleSvg.replace('<svg ', '<svg style="height:100%;max-width:100%" ') }} />
                : <span style={{ fontSize: 12 }}>No code to print</span>}
              {sample.price && <strong style={{ fontSize: 20 }}>{sample.price}</strong>}
            </div>
          </div>
        )}

        <div className={styles.toolbar}>
          <SearchBox value={search} onChange={setSearch} label={source === 'items' ? 'Find items' : 'Find bins'} placeholder={source === 'items' ? 'Name, SKU, barcode or category' : 'Bin code, zone or place'} />
          {source === 'bins' && data && data.places.length > 1 && (
            <label>Place
              <select value={place} onChange={(e) => setPlace(e.target.value)}>
                <option value="">All places</option>
                {data.places.map((p) => <option key={p.id} value={p.id}>{p.name}</option>)}
              </select>
            </label>
          )}
          <span className="row-actions">
            <button type="button" className="small" onClick={() => setPicked({ ...picked, ...Object.fromEntries(shownIds.map((id) => [id, picked[id] || 1])) })}>One each for all shown</button>
            {source === 'items' && <button type="button" className="small" onClick={() => setPicked({ ...picked, ...Object.fromEntries(items.filter((i) => i.quantity > 0).map((i) => [i.id, Math.min(99, i.quantity)])) })}>One per unit in stock</button>}
            {count > 0 && <button type="button" className="small ghost" onClick={() => setPicked({})}>Clear</button>}
          </span>
        </div>

        {!data ? <SkeletonTable rows={6} columns={4} /> : source === 'items' ? (
          items.length === 0 ? <EmptyState compact icon={q ? 'search' : 'inventory'} title={q ? 'No items match' : 'No items yet'} line={q ? 'Try another search.' : 'Add items in Inventory first.'} /> : (
            <div className="table-wrap"><table>
              <thead><tr><th>Item</th><th className={styles.hideSm}>Code on the label</th><th className={`num ${styles.hideSm}`}>In stock</th><th className="num">Labels</th></tr></thead>
              <tbody>{items.map((i) => {
                const code = itemCode(i);
                const bad = code && symbology === 'code128' ? code128Problem(code) : null;
                return (
                  <tr key={i.id}>
                    <td>{i.name}{i.sku && <span className="muted small" style={{ display: 'block' }}>{i.sku}</span>}</td>
                    <td className={styles.hideSm}>{code ? <code>{code}</code> : <span className="muted">None</span>}{bad && <span className="small" style={{ display: 'block' }}>{bad}</span>}</td>
                    <td className={`num ${styles.hideSm}`}>{i.quantity} <span className="muted small">{i.unit}</span></td>
                    <td className="num"><input type="number" inputMode="numeric" min={0} max={99} style={{ width: 64 }} aria-label={`Labels for ${i.name}`}
                      value={picked[i.id] || 0} onChange={(e) => setN(i.id, Number(e.target.value))} /></td>
                  </tr>
                );
              })}</tbody>
            </table></div>
          )
        ) : bins.length === 0 ? (
          <EmptyState compact icon={q ? 'search' : 'inventory'} title={q ? 'No bins match' : 'No bins yet'} line={q ? 'Try another search.' : 'Set up bins under Bins and cycle counts, then print a label for each shelf.'}
            action={q ? undefined : { label: 'Set up bins', href: '/dashboard/inventory/bins' }} />
        ) : (
          <div className="table-wrap"><table>
            <thead><tr><th>Bin</th><th className={styles.hideSm}>Place</th><th className={styles.hideSm}>Zone</th><th className="num">Labels</th></tr></thead>
            <tbody>{bins.map((b) => (
              <tr key={b.id}>
                <td><code>{b.code}</code></td>
                <td className={styles.hideSm}>{b.location}</td>
                <td className={styles.hideSm}>{b.zone || <span className="muted">—</span>}</td>
                <td className="num"><input type="number" inputMode="numeric" min={0} max={99} style={{ width: 64 }} aria-label={`Labels for bin ${b.code}`}
                  value={picked[b.id] || 0} onChange={(e) => setN(b.id, Number(e.target.value))} /></td>
              </tr>
            ))}</tbody>
          </table></div>
        )}
      </section>
      <p className="muted small">Barcodes are Code 128, which every handheld and register scanner reads. QR codes suit phone cameras. Labels picked on both tabs print together.</p>
    </div>
  );
}
