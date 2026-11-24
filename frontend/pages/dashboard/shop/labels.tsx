import { useCallback, useEffect, useMemo, useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { Attention } from '@/components/ShopNav';
import ShopNav, { amount } from '@/components/ShopNav';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { qrSvgPath } from '@/lib/qr';
import { ean13Modules, unitPrice } from '@/lib/scaleLabels';
import s from '@/styles/shop.module.css';

export default function ShopLabels() {
  return <AppShell><LabelsApp /></AppShell>;
}

const SIZES: Record<string, { name: string; w: number; h: number; cols: number }> = {
  small: { name: 'Small (38 × 21 mm, 5 across)', w: 38, h: 21, cols: 5 },
  medium: { name: 'Medium (63 × 38 mm, 3 across)', w: 63, h: 38, cols: 3 },
  large: { name: 'Large (99 × 57 mm, 2 across)', w: 99, h: 57, cols: 2 }
};

const esc = (v: unknown) => String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

// The barcode as an SVG string: EAN-13 bars when the code is EAN-13, otherwise a small QR code
function barcodeSvg(code: string): string {
  const ean = ean13Modules(code);
  if (ean) {
    let x = 0;
    let rects = '';
    const guard = (i: number) => i < 3 || (i >= 45 && i < 50) || i >= 92;
    for (let i = 0; i < 95; i += 1) {
      if (ean.modules[i] === '1') rects += `<rect x="${x + 9}" y="0" width="1" height="${guard(i) ? 46 : 40}"/>`;
      x += 1;
    }
    const d = ean.code;
    const text = `<text x="4" y="52">${d[0]}</text><text x="${9 + 3 + 21}" y="52" text-anchor="middle">${d.slice(1, 7)}</text><text x="${9 + 50 + 21}" y="52" text-anchor="middle">${d.slice(7)}</text>`;
    return `<svg viewBox="0 0 113 54" xmlns="http://www.w3.org/2000/svg" class="bars" shape-rendering="crispEdges"><g fill="#000">${rects}</g><g font-family="monospace" font-size="7" fill="#000">${text}</g></svg>`;
  }
  try {
    const qr = qrSvgPath(code);
    return `<svg viewBox="0 0 ${qr.size} ${qr.size}" xmlns="http://www.w3.org/2000/svg" class="qr" shape-rendering="crispEdges"><path d="${qr.path}" fill="#000"/></svg>`;
  } catch {
    return '';
  }
}

function LabelsApp() {
  const [items, setItems] = useState<any[] | null>(null);
  const [info, setInfo] = useState<Map<string, any>>(new Map());
  const [currency, setCurrency] = useState('USD');
  const [shop, setShop] = useState('');
  const [error, setError] = useState('');
  const [search, setSearch] = useState('');
  const [picked, setPicked] = useState<Record<string, number>>({});
  const [size, setSize] = useState('medium');

  const load = useCallback(async () => {
    try {
      const [reg, g]: any = await Promise.all([rpc('commerce', 'register_data'), rpc('commerce', 'grocery_data')]);
      setItems(reg?.items || []); setCurrency(reg?.currency || 'USD'); setShop(g?.shop_name || '');
      setInfo(new Map((g?.items || []).map((x: any) => [x.item_id, x])));
      setError('');
    } catch (err: any) { setError(err.message); }
  }, []);
  useEffect(() => { load(); }, [load]);

  // A weighed item's shelf price is per kg; everything else shows its till price and, with a pack size, the unit price
  const labelFor = useCallback((i: any) => {
    const g = info.get(i.id);
    if (g?.by_weight) return { price: amount(g.price_per_kg, currency), per: 'per kg', unit: '', code: i.barcode || '' };
    const u = unitPrice(Number(i.price), g?.content_qty, g?.content_unit);
    return { price: amount(i.price, currency), per: g?.content_qty ? `${Number(g.content_qty)} ${g.content_unit}` : '', unit: u ? `${amount(u.value, currency)} per ${u.per}` : '', code: i.barcode || i.sku || '' };
  }, [info, currency]);

  const rows = useMemo(() => (items || []).filter((i) => !search.trim() || `${i.name} ${i.sku || ''} ${i.barcode || ''}`.toLowerCase().includes(search.trim().toLowerCase())).slice(0, 300), [items, search]);
  const chosen = (items || []).filter((i) => picked[i.id] > 0);
  const count = chosen.reduce((n, i) => n + picked[i.id], 0);

  const print = () => {
    const sz = SIZES[size];
    const cells = chosen.flatMap((i) => Array.from({ length: picked[i.id] }, () => i)).map((i) => {
      const l = labelFor(i);
      return `<div class="label"><div class="name">${esc(i.name)}</div><div class="row"><div class="price">${esc(l.price)}<small>${esc(l.per)}</small></div>
        ${l.code ? `<div class="code">${barcodeSvg(l.code)}</div>` : ''}</div>${l.unit ? `<div class="unit">${esc(l.unit)}</div>` : ''}</div>`;
    }).join('');
    const html = `<!doctype html><html><head><meta charset="utf-8"><title>Shelf labels</title><style>
      @page{size:A4;margin:8mm}body{margin:0;font-family:system-ui,sans-serif;color:#000}
      .sheet{display:grid;grid-template-columns:repeat(${sz.cols},${sz.w}mm);gap:2mm}
      .label{box-sizing:border-box;width:${sz.w}mm;height:${sz.h}mm;border:0.2mm dashed #999;padding:1.5mm 2mm;overflow:hidden;display:flex;flex-direction:column;break-inside:avoid}
      .name{font-size:${size === 'small' ? 7 : 10}pt;font-weight:600;line-height:1.15;max-height:2.4em;overflow:hidden}
      .row{flex:1;display:flex;align-items:flex-end;justify-content:space-between;gap:2mm}
      .price{font-size:${size === 'small' ? 11 : size === 'medium' ? 18 : 26}pt;font-weight:800;line-height:1}
      .price small{display:block;font-size:6.5pt;font-weight:400;color:#333}
      .code svg.bars{height:${size === 'small' ? 9 : 14}mm;width:auto;display:block}.code svg.qr{height:${size === 'small' ? 9 : 14}mm;width:auto;display:block}
      .unit{font-size:${size === 'small' ? 6 : 7.5}pt;color:#222;margin-top:0.5mm}
      .shop{font-size:7pt;color:#666;margin:0 0 3mm}@media print{.shop{display:none}.label{border-color:#ccc}}
      </style></head><body><p class="shop">${esc(shop)} · ${count} labels · Print at 100% scale (no “fit to page”).</p><div class="sheet">${cells}</div></body></html>`;
    const win = window.open('', '_blank', 'width=900,height=700');
    if (!win) { toast.error('The label window was blocked', { detail: 'Allow pop-ups for this site, then try again' }); return; }
    win.document.open(); win.document.write(html); win.document.close(); win.focus();
    win.setTimeout(() => win.print(), 250);
  };

  const head = (
    <div className="page-head">
      <div>
        <h1>Shelf labels</h1>
        <p className="muted">Pick items, choose a label size and print on A4 label sheets or plain paper. Labels show the price, the barcode and the unit price when the pack size is set under Scale and weighed items.</p>
      </div>
      {count > 0 && <button type="button" className="primary" onClick={print}>Print {count} label{count === 1 ? '' : 's'}</button>}
    </div>
  );
  if (error) return <div className="stack"><ShopNav />{head}<ErrorNotice title="Items didn’t load" message={error} onRetry={load} /></div>;
  if (!items) return <div className="stack"><ShopNav />{head}<SkeletonTable rows={6} columns={4} /></div>;

  const sample = chosen[0] || rows[0];
  const sl = sample ? labelFor(sample) : null;
  return (
    <div className="stack">
      <ShopNav />
      {head}
      <Attention clear="Every item has a price and a barcode." items={[
        (() => { const n = (items || []).filter((i) => !(Number(i.price) > 0)).length; return n > 0 && { label: `${n} ${n === 1 ? 'item has' : 'items have'} no price, so the label would be blank`, href: '/dashboard/shop/products', cta: 'Fix', tone: 'danger' as const }; })(),
        (() => { const n = (items || []).filter((i) => !i.barcode).length; return n > 0 && { label: `${n} ${n === 1 ? 'item has' : 'items have'} no barcode, so the register can’t scan it`, href: '/dashboard/inventory', cta: 'Add', tone: 'warn' as const }; })()
      ]} />
      <section className="card">
        <div className={s.title}>
          <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Find items" aria-label="Find items" style={{ maxWidth: 280 }} />
          <span style={{ display: 'flex', gap: 8, flexWrap: 'wrap' }}>
            <select value={size} onChange={(e) => setSize(e.target.value)} aria-label="Label size">{Object.entries(SIZES).map(([k, v]) => <option key={k} value={k}>{v.name}</option>)}</select>
            <button type="button" className="small" onClick={() => setPicked({ ...picked, ...Object.fromEntries(rows.map((r) => [r.id, picked[r.id] || 1])) })}>Pick all shown</button>
            {count > 0 && <button type="button" className="small ghost" onClick={() => setPicked({})}>Clear</button>}
          </span>
        </div>
        {sample && sl && (
          <div aria-label="Label preview" style={{ border: '1px dashed var(--border-strong)', borderRadius: 6, padding: 10, maxWidth: 300, margin: '0 0 12px', background: 'var(--surface)', color: 'var(--text)' }}>
            <div style={{ fontWeight: 600 }}>{sample.name}</div>
            <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'flex-end', gap: 8 }}>
              <div style={{ fontSize: 24, fontWeight: 800, lineHeight: 1 }}>{sl.price}<div style={{ fontSize: 11, fontWeight: 400 }}>{sl.per}</div></div>
              {sl.code && <div style={{ height: 48 }} dangerouslySetInnerHTML={{ __html: barcodeSvg(sl.code).replace('<svg ', '<svg height="48" ') }} />}
            </div>
            {sl.unit && <div style={{ fontSize: 11 }}>{sl.unit}</div>}
          </div>
        )}
        <div className={`table-wrap ${s.hide2} ${s.hide4}`}><table>
          <thead><tr><th>Item</th><th>Barcode</th><th className="num">Price</th><th>Unit price</th><th className="num">Labels</th></tr></thead>
          <tbody>{rows.map((i) => {
            const l = labelFor(i);
            return (
              <tr key={i.id}>
                <td>{i.name}</td><td>{l.code || <span className="muted">None (add one in Inventory)</span>}</td>
                <td className="num">{l.price} {l.per && <span className="muted small">{l.per}</span>}</td><td>{l.unit}</td>
                <td className="num"><input type="number" min={0} max={99} value={picked[i.id] || 0} aria-label={`Labels for ${i.name}`} style={{ width: 64 }}
                  onChange={(e) => setPicked({ ...picked, [i.id]: Math.max(0, Math.min(99, Math.round(Number(e.target.value)) || 0)) })} /></td>
              </tr>
            );
          })}</tbody>
        </table></div>
      </section>
    </div>
  );
}
