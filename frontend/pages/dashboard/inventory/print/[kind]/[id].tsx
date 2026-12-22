import Link from 'next/link';
import { useRouter } from 'next/router';
import { useEffect, useState } from 'react';
import AppShell from '@/components/AppShell';
import BrandedDocument, { useDocumentBranding } from '@/components/BrandedDocument';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonText } from '@/components/Skeleton';
import { formatDate, money, queryId } from '@/lib/api';
import { rpc } from '@/lib/db';

// Delivery notes, goods-in notes, transfers and stock changes on the company letterhead (inventory.stock_document, migration 8963).
// "Print or save as PDF" uses the browser's own PDF printer.
type Kind = 'delivery' | 'receipt' | 'transfer' | 'stock_change';
type Place = { name: string; address: string | null; contact: string | null; phone: string | null } | null;
type Party = { name: string | null; address: string | null; phone: string | null; email: string | null } | null;
type Line = {
  description: string | null; sku: string | null; unit: string | null; quantity: number; bin?: string | null; rejected?: number; reason?: string | null;
  lot?: string | null; expiry?: string | null; received?: number; value?: number;
};
type Doc = {
  kind: Kind; number: string; status: string; date: string; order?: string | null; carrier?: string | null; tracking?: string | null; delivery_ref?: string | null;
  received_by?: string | null; prepared_by?: string | null; approved_by?: string | null; expected?: string | null; notes?: string | null; decision_note?: string | null;
  from: Place; to?: Place; party?: Party; lines: Line[]; custom?: { label: string; value: string }[];
  signature: { name: string; image: string | null; at: string } | null;
};

const KINDS: Record<Kind, { title: string; back: string; backLabel: string; date: string }> = {
  delivery: { title: 'Delivery note', back: '/dashboard/revenue/fulfilment', backLabel: 'Fulfilment', date: 'Date' },
  receipt: { title: 'Goods received note', back: '/dashboard/inventory/receiving', backLabel: 'Goods in', date: 'Received' },
  transfer: { title: 'Stock transfer', back: '/dashboard/inventory/transfers', backLabel: 'Transfers', date: 'Date' },
  stock_change: { title: 'Stock change', back: '/dashboard/inventory/adjustments', backLabel: 'Stock changes', date: 'Date' }
};
const STATUS: Record<string, string> = {
  picking: 'Not sent yet', delivered: 'Delivered', cancelled: 'Cancelled', draft: 'Draft', requested: 'Waiting for approval', approved: 'Approved', in_transit: 'In transit',
  done: 'Received', received: 'Received', pending: 'Waiting for approval', applied: 'Done', rejected: 'Turned down', withdrawn: 'Withdrawn'
};
const isKind = (kind: string): kind is Kind => kind in KINDS;
const qty = (n: number | string | null | undefined) => Number(n || 0).toLocaleString(undefined, { maximumFractionDigits: 2 });
const placeLines = (p: Place | undefined) => (p ? [p.name, p.address, p.contact, p.phone] : []);

export default function StockDocumentPrint() {
  return <AppShell><StockDocument /></AppShell>;
}

function StockDocument() {
  const router = useRouter();
  const id = queryId(router.query.id);
  const kind = String(router.query.kind || '');
  const brand = useDocumentBranding();
  const [doc, setDoc] = useState<Doc | null>(null);
  const [error, setError] = useState('');

  const load = () => rpc<Doc>('inventory', 'stock_document', { p_kind: kind, p_id: id })
    .then((row) => { setDoc(row); setError(''); }).catch((err) => setError(err.message));
  useEffect(() => { if (id && isKind(kind)) load(); }, [id, kind]);

  if (router.isReady && (!id || !isKind(kind))) return <div className="stack"><ErrorNotice title="No document chosen" message="Open one from Goods in, Transfers, Stock changes or Fulfilment." /></div>;
  if (error) return <div className="stack"><ErrorNotice title="The document didn’t load" message={error} onRetry={() => { load(); }} /></div>;
  if (!doc) return <div className="stack"><div className="card"><SkeletonText lines={8} /></div></div>;

  const about = KINDS[doc.kind];
  const parties = [
    ...(doc.kind === 'delivery' && doc.party ? [{ label: 'Deliver to', lines: [doc.party.name, doc.party.address, doc.party.phone] }] : []),
    ...(doc.kind === 'receipt' && doc.party ? [{ label: 'Supplier', lines: [doc.party.name, doc.party.address, doc.party.phone] }] : []),
    ...(doc.from ? [{ label: doc.kind === 'receipt' ? 'Received at' : doc.kind === 'stock_change' ? 'Place' : 'From', lines: placeLines(doc.from) }] : []),
    ...(doc.to ? [{ label: 'To', lines: placeLines(doc.to) }] : [])
  ];

  return (
    <div className="stack">
      <div className="page-head no-print">
        <div>
          <p className="muted"><Link href={about.back}>← {about.backLabel}</Link></p>
          <h1>{doc.number}</h1>
        </div>
        <div className="row-actions"><button type="button" className="primary always" onClick={() => window.print()}>Print or save as PDF</button></div>
      </div>
      <BrandedDocument kind="stock" title={about.title} brand={brand} number={doc.number}
        meta={[
          [about.date, formatDate(doc.date)],
          ['Status', STATUS[doc.status] || doc.status],
          [doc.kind === 'receipt' ? 'Purchase order' : 'Order', doc.order],
          ['Supplier’s note', doc.delivery_ref],
          ['Expected', doc.expected ? formatDate(doc.expected) : null],
          ['Carrier', doc.carrier],
          ['Tracking', doc.tracking],
          ['Received by', doc.received_by],
          ['Prepared by', doc.prepared_by],
          ['Approved by', doc.approved_by],
          ...(doc.custom || []).map((field): [string, string] => [field.label, field.value])
        ]}
        parties={parties}>
        <Lines doc={doc} />
        {doc.notes && <p className="wrap">{doc.notes}</p>}
        {doc.decision_note && <p className="wrap">Approval note: {doc.decision_note}</p>}
        <SignatureBlock doc={doc} />
      </BrandedDocument>
    </div>
  );
}

function Lines({ doc }: { doc: Doc }) {
  const has = (field: keyof Line) => doc.lines.some((line) => line[field] !== null && line[field] !== undefined && line[field] !== '');
  const lots = has('lot'), bins = has('bin') && doc.kind !== 'delivery';
  const picking = doc.kind === 'delivery' && doc.status === 'picking' && has('bin');
  const rejected = doc.lines.some((line) => Number(line.rejected) > 0);
  const received = doc.kind === 'transfer' && !['draft', 'requested', 'approved'].includes(doc.status);
  const value = doc.kind === 'stock_change';
  return (
    <div className="table-wrap">
      <table>
        <thead><tr><th>Item</th>{lots && <th>Lot and expiry</th>}{(bins || picking) && <th>Bin</th>}<th className="num">Quantity</th>
          {rejected && <th className="num">Rejected</th>}{received && <th className="num">Received</th>}{value && <th className="num">Value at cost</th>}</tr></thead>
        <tbody>
          {doc.lines.map((line, n) => (
            <tr key={n}>
              <td className="wrap">{line.description}{line.sku && <div className="muted small">{line.sku}</div>}</td>
              {lots && <td>{line.lot || '—'}{line.expiry && <div className="muted small">Expires {formatDate(line.expiry)}</div>}</td>}
              {(bins || picking) && <td>{line.bin || '—'}</td>}
              <td className="num">{qty(line.quantity)}{line.unit ? ` ${line.unit}` : ''}</td>
              {rejected && <td className="num">{Number(line.rejected) ? qty(line.rejected) : '—'}{line.reason && <div className="muted small">{line.reason}</div>}</td>}
              {received && <td className="num">{qty(line.received)}</td>}
              {value && <td className="num">{Number(line.value) ? money(line.value || 0) : '—'}</td>}
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}

// The saved signature, and lines to sign by hand on paper for anyone still to sign
function SignatureBlock({ doc }: { doc: Doc }) {
  const signedAs = doc.kind === 'delivery' ? 'Received by' : 'Approved by';
  const names = doc.kind === 'transfer' ? ['Sent by', 'Received by'] : doc.kind === 'receipt' ? ['Checked by'] : doc.signature ? [] : [signedAs];
  return (
    <>
      {doc.signature && (
        <div style={{ marginTop: 28, breakInside: 'avoid' }}>
          <div className="muted small">{signedAs}</div>
          {doc.signature.image && <img src={doc.signature.image} alt={`Signature of ${doc.signature.name}`} style={{ height: 70, maxWidth: 260, display: 'block' }} />}
          <div>{doc.signature.name}, {formatDate(doc.signature.at)}</div>
        </div>
      )}
      {names.length > 0 && (
        <div style={{ display: 'flex', gap: 40, marginTop: 60, breakInside: 'avoid' }}>
          {names.map((name) => <div key={name} className="small" style={{ flex: '1 1 0', maxWidth: 260, borderTop: '1px solid currentColor', paddingTop: 6 }}>{name}, name and date</div>)}
        </div>
      )}
    </>
  );
}
