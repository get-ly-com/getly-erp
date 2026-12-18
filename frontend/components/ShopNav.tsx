import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useRef } from 'react';
import { useWords } from '@/components/AppShell';
import { pluralize } from '@/lib/industry';
import { qrSvgPath } from '@/lib/qr';
import s from '@/styles/shop.module.css';

export const SECTIONS = [
  { name: 'Overview', path: '/dashboard/shop' },
  { name: 'Register', path: '/dashboard/shop/register' },
  { name: 'Till setup by industry', path: '/dashboard/shop/pos-industry' },
  { name: 'Tickets and rentals', path: '/dashboard/shop/tickets' },
  { name: 'Orders', path: '/dashboard/shop/orders' },
  { name: 'Draft orders', path: '/dashboard/shop/drafts' },
  { name: 'Returns', path: '/dashboard/shop/returns' },
  { name: 'Orders to check', path: '/dashboard/shop/order-checks' },
  { name: 'Customers', path: '/dashboard/shop/customers' },
  { name: 'Tables', path: '/dashboard/shop/floor' },
  { name: 'Kitchen', path: '/dashboard/shop/kitchen' },
  { name: 'Menu options', path: '/dashboard/shop/modifiers' },
  { name: 'Delivery', path: '/dashboard/shop/delivery' },
  { name: 'Click and collect', path: '/dashboard/shop/click-collect' },
  { name: 'Channels', path: '/dashboard/shop/channels' },
  { name: 'Shipping', path: '/dashboard/shop/shipping' },
  { name: 'Shipping rates', path: '/dashboard/shop/shipping-rates' },
  { name: 'Food cost', path: '/dashboard/shop/food-cost' },
  { name: 'Products', path: '/dashboard/shop/products' },
  { name: 'Stock health', path: '/dashboard/shop/stock-health' },
  { name: 'Collections', path: '/dashboard/shop/collections' },
  { name: 'Bundles', path: '/dashboard/shop/bundles' },
  { name: 'Discounts', path: '/dashboard/shop/discounts' },
  { name: 'Sales, pre-orders, subscribe', path: '/dashboard/shop/offers' },
  { name: 'Gift cards', path: '/dashboard/shop/gift-cards' },
  { name: 'Store credit', path: '/dashboard/shop/store-credit' },
  { name: 'Instalments', path: '/dashboard/shop/instalments' },
  { name: 'Pharmacy', path: '/dashboard/shop/pharmacy' },
  { name: 'Scale', path: '/dashboard/shop/scale' },
  { name: 'Jewellery', path: '/dashboard/shop/jewellery' },
  { name: 'Parking', path: '/dashboard/shop/parking' },
  { name: 'Parking tools', path: '/dashboard/shop/parking-tools' },
  { name: 'Car wash', path: '/dashboard/shop/car-wash' },
  { name: 'Car wash tools', path: '/dashboard/shop/car-wash-tools' },
  { name: 'Shelf labels', path: '/dashboard/shop/labels' },
  { name: 'Abandoned carts', path: '/dashboard/shop/abandoned' },
  { name: 'Order emails', path: '/dashboard/shop/emails' },
  { name: 'Reviews', path: '/dashboard/shop/reviews' },
  { name: 'Grow', path: '/dashboard/shop/grow' },
  { name: 'Live chat', path: '/dashboard/shop/chat' },
  { name: 'SEO', path: '/dashboard/shop/seo' },
  { name: 'Search', path: '/dashboard/shop/search' },
  { name: 'Geo rules', path: '/dashboard/shop/geo' },
  { name: 'Product extras', path: '/dashboard/shop/product-extras' },
  { name: 'Cash drawer', path: '/dashboard/shop/shifts' },
  { name: 'Leak detector', path: '/dashboard/shop/leaks' },
  { name: 'Theme', path: '/dashboard/shop/theme' },
  { name: 'Footer', path: '/dashboard/shop/footer' },
  { name: 'Payments', path: '/dashboard/shop/payments' },
  { name: 'Payouts', path: '/dashboard/shop/payouts' },
  { name: 'E-invoices', path: '/dashboard/shop/einvoices' },
  { name: 'Settings', path: '/dashboard/shop/settings' }
];

export default function ShopNav() {
  const { pathname } = useRouter();
  const nav = useRef<HTMLElement>(null);
  const words = useWords();
  // On a phone the sections scroll sideways in one row; keep the current one in view.
  useEffect(() => {
    nav.current?.querySelector<HTMLElement>('[aria-current="page"]')?.scrollIntoView({ block: 'nearest', inline: 'center' });
  }, [pathname]);
  const label = (name: string, path: string) =>
    path === '/dashboard/shop/orders' ? pluralize(words.order) : path === '/dashboard/shop/customers' ? words.customers : name;
  return (
    <nav ref={nav} className={`subnav ${s.shopNav}`} aria-label="Shop">
      {SECTIONS.map(({ name, path }) => (
        <Link key={path} href={path} className={pathname === path ? 'active' : ''} aria-current={pathname === path ? 'page' : undefined}>{label(name, path)}</Link>
      ))}
    </nav>
  );
}

// Order status: [badge class, label]
export const ORDER_STATUS: Record<string, [string, string]> = {
  new: ['new', 'New'],
  paid: ['paid', 'Paid'],
  packed: ['pending', 'Packed'],
  shipped: ['delivered', 'Shipped'],
  cancelled: ['cancelled', 'Cancelled'],
  refunded: ['void', 'Refunded']
};

export const PAY_METHOD: Record<string, string> = {
  card_online: 'Card online',
  bank_transfer: 'Bank transfer',
  pay_on_delivery: 'Pay on delivery',
  register: 'In store'
};

export const TENDER: Record<string, string> = { cash: 'Cash', card: 'Card', bank: 'Bank transfer', online: 'Card online', gift_card: 'Gift card' };

export const StatusBadge = ({ status }: { status: string }) => {
  const [tone, label] = ORDER_STATUS[status] || ['', status];
  return <span className={`badge ${tone}`}>{label}</span>;
};

// Paid / unpaid as text, never colour alone
export const UnpaidBadge = ({ order }: { order: { paid_at?: string | null; status: string } }) =>
  !order.paid_at && !['cancelled', 'refunded'].includes(order.status) ? <span className="badge unpaid">Unpaid</span> : null;

// Whole-number money for chart axes and readouts
export const money0 = (currency?: string) => (n: number) => {
  try {
    return Number(n || 0).toLocaleString(undefined, { style: 'currency', currency: currency || 'USD', maximumFractionDigits: 0 });
  } catch {
    return String(Math.round(n || 0));
  }
};

export const amount = (value: number | string | null | undefined, currency?: string) => {
  try {
    return Number(value || 0).toLocaleString(undefined, { style: 'currency', currency: currency || 'USD' });
  } catch {
    return Number(value || 0).toFixed(2);
  }
};

// Two-decimal sums without floating point drift
export const cents = (value: number) => Math.round((value + Number.EPSILON) * 100) / 100;

const esc = (value: unknown) => String(value ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));

// Opens a plain receipt in a new window and asks the browser to print it
// Pakistan FBR POS: the FBR invoice number and its QR code, which every Tier-1 retail receipt must carry
// (einvoice.fbr_documents, migration 1005). Shown only when the sale was reported to FBR.
export function fbrBlock(fbr: any, cur: string) {
  if (!fbr || fbr.kind !== 'pos') return '';
  if (fbr.status !== 'accepted' || !fbr.fbr_number) {
    return fbr.status === 'demo' ? '' : '<p style="margin-top:12px">FBR invoice number: waiting to report to FBR. It prints on a reprint once FBR has it.</p>';
  }
  let svg = '';
  try {
    const q = qrSvgPath(String(fbr.fbr_number));
    svg = `<svg viewBox="0 0 ${q.size} ${q.size}" width="96" height="96" shape-rendering="crispEdges" role="img" aria-label="FBR QR code"><rect width="100%" height="100%" fill="#fff"/><path d="${q.path}" fill="#000"/></svg>`;
  } catch { /* the number still prints */ }
  const fee = Number(fbr.fee) > 0 ? `<p>FBR POS service fee: ${esc(amount(fbr.fee, cur))}</p>` : '';
  return `<div style="margin-top:12px;text-align:center;border-top:1px dashed #999;padding-top:10px">
    <p style="color:#111;font-weight:700">FBR POS invoice</p>${fbr.seller_strn ? `<p>STRN ${esc(fbr.seller_strn)}${fbr.pos_id ? ` · POS ${esc(fbr.pos_id)}` : ''}</p>` : ''}<p style="color:#111;font-family:monospace">${esc(fbr.fbr_number)}</p>
    ${svg ? `<div style="margin:6px auto 2px;width:96px">${svg}</div>` : ''}${fee}
    <p><small>Verify this invoice on FBR’s Tax Asaan app${fbr.environment === 'sandbox' ? ' · FBR sandbox (test)' : ''}</small></p></div>`;
}

// Industry details kept with a till sale (ticket, rental, warranty, serials, gift note, receipt note)
function extraBlock(x: any) {
  if (!x) return '';
  const date = (v: string) => { try { return new Date(v).toLocaleDateString(); } catch { return v; } };
  const rows: string[] = [];
  if (x.ticket) rows.push(`<p style="margin-top:10px;font-size:15px"><strong>Ticket ${esc(x.ticket)}</strong>${x.pickup_on ? ` · ready by ${esc(date(x.pickup_on))}` : ''}</p>`);
  if (x.rental_return_on) rows.push(`<p style="margin-top:6px"><strong>Due back ${esc(date(x.rental_return_on))}</strong></p>`);
  if (Number(x.warranty_months) > 0) rows.push(`<p style="margin-top:6px">Warranty: ${esc(x.warranty_months)} months</p>`);
  if (Array.isArray(x.serials) && x.serials.length) rows.push(`<p style="margin-top:6px"><small>${x.serials.map((v: any) => `${esc(v.item || '')} ${esc(v.serial)}`).join('<br>')}</small></p>`);
  if (x.gift_note) rows.push(`<p style="margin-top:10px;font-style:italic">${esc(x.gift_note)}</p>`);
  if (x.receipt_note) rows.push(`<p style="margin-top:10px"><small>${esc(x.receipt_note)}</small></p>`);
  return rows.join('');
}

export function printReceipt(detail: any) {
  const o = detail.order;
  const cur = o.currency;
  const rows = (detail.lines || []).map((l: any) => `
    <tr><td>${esc(l.quantity)} x ${esc(l.name)}${Number(l.discount) > 0 ? `<br><small>Discount -${esc(amount(l.discount, cur))}</small>` : ''}</td>
    <td class="n">${esc(amount(l.net, cur))}</td></tr>`).join('');
  const pays = (detail.payments || []).map((p: any) => `
    <tr><td>${esc(TENDER[p.method] || p.method)}${p.tendered ? ` (taken ${esc(amount(p.tendered, cur))})` : ''}</td><td class="n">${esc(amount(p.amount, cur))}</td></tr>
    ${Number(p.change) > 0 ? `<tr><td>Change</td><td class="n">${esc(amount(p.change, cur))}</td></tr>` : ''}`).join('');
  const html = `<!doctype html><html><head><meta charset="utf-8"><title>Receipt ${esc(o.number)}</title>
    <style>body{font:13px/1.45 system-ui,sans-serif;max-width:320px;margin:16px auto;color:#111}h1{font-size:16px;margin:0 0 2px;text-align:center}
    p{margin:0;text-align:center;color:#555}table{width:100%;border-collapse:collapse;margin-top:12px}td{padding:3px 0;vertical-align:top}
    .n{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}.t td{border-top:1px solid #999;font-weight:700}small{color:#666}</style></head>
    <body><h1>${esc(detail.shop_name)}</h1><p>${o.channel === 'pos' ? 'Sale' : 'Order'} #${esc(o.number)} · ${esc(new Date(o.created_at).toLocaleString())}</p>
    ${detail.invoice ? `<p>Invoice ${esc(detail.invoice.number)}</p>` : ''}
    <table>${rows}
    <tr class="t"><td>Subtotal</td><td class="n">${esc(amount(o.subtotal, cur))}</td></tr>
    ${Number(o.shipping) > 0 ? `<tr><td>Shipping</td><td class="n">${esc(amount(o.shipping, cur))}</td></tr>` : ''}
    <tr><td>Tax</td><td class="n">${esc(amount(o.tax, cur))}</td></tr>
    ${Number(o.points_value) > 0 ? `<tr><td>Points used (${esc(o.points_redeemed)})</td><td class="n">-${esc(amount(o.points_value, cur))}</td></tr>` : ''}
    <tr class="t"><td>Total</td><td class="n">${esc(amount(Number(o.total) - Number(o.points_value), cur))}</td></tr>
    ${pays}
    ${Number(o.refunded) > 0 ? `<tr><td>Refunded</td><td class="n">-${esc(amount(o.refunded, cur))}</td></tr>` : ''}
    </table>
    ${o.points_earned > 0 ? `<p style="margin-top:10px">${esc(o.customer_name)} earned ${esc(o.points_earned)} points</p>` : ''}
    ${fbrBlock(detail.fbr, cur)}
    ${extraBlock(detail.extra)}
    <p style="margin-top:14px">Thank you</p></body></html>`;
  const win = window.open('', '_blank', 'width=380,height=640');
  if (!win) return false;
  win.document.open();
  win.document.write(html);
  win.document.close();
  win.focus();
  win.setTimeout(() => win.print(), 150);
  return true;
}

// "Needs attention" box: what to do next on this screen. Falsy items are dropped; an empty list shows a calm all-clear line.
export type AttentionItem = { label: string; href?: string; onClick?: () => void; cta?: string; tone?: 'warn' | 'danger' } | false | null | undefined | 0 | '';
export function Attention({ items, clear = 'Nothing needs you right now.' }: { items: AttentionItem[]; clear?: string }) {
  const list = items.filter(Boolean) as Exclude<AttentionItem, false | null | undefined | 0 | ''>[];
  return (
    <section className="card" aria-label="Needs attention">
      <h2 className={s.title}>Needs attention <span className="muted small">{list.length ? `${list.length} ${list.length === 1 ? 'thing' : 'things'}` : 'All clear'}</span></h2>
      {list.length === 0 ? <p className={`${s.goodDot} muted`} style={{ margin: 0 }}>{clear}</p> : (
        <ul className={s.attention}>
          {list.map((a) => {
            const body = <><span className={a.tone === 'danger' ? s.dangerDot : s.warnDot}>{a.label}</span>{a.cta && <span className="muted small">{a.cta} &rarr;</span>}</>;
            return (
              <li key={a.label}>
                {a.href ? <Link href={a.href}>{body}</Link>
                  : a.onClick ? <button type="button" className={`${s.attnBtn} always`} onClick={a.onClick}>{body}</button>
                  : <span>{body}</span>}
              </li>
            );
          })}
        </ul>
      )}
    </section>
  );
}
