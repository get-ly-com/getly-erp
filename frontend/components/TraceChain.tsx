import Link from 'next/link';
import { useEffect, useState } from 'react';
import { StatusPill } from '@/components/AccountingKit';
import Modal from '@/components/Modal';
import { SkeletonText } from '@/components/Skeleton';
import { formatDate, money } from '@/lib/api';
import { rpc } from '@/lib/db';
import s from '@/styles/trace.module.css';

export type TraceKind = 'deal' | 'quote' | 'order' | 'job' | 'invoice' | 'payment' | 'request' | 'rfq' | 'po' | 'receipt' | 'bill';

const KIND: Record<string, string> = {
  deal: 'Deal', quote: 'Quote', order: 'Sales order', job: 'Field job', invoice: 'Invoice', payment: 'Payment',
  request: 'Purchase request', rfq: 'Request for quotes', po: 'Purchase order', receipt: 'Goods received', bill: 'Bill',
};

const EVENT: Record<string, string> = {
  'order.confirmed': 'Sales order confirmed', 'order.invoiced': 'Order invoiced', 'order.cancelled': 'Order cancelled',
  'quote.draft': 'Quote drafted', 'quote.sent': 'Quote sent', 'quote.accepted': 'Quote accepted',
  'invoice.created': 'Invoice created', 'invoice.sent': 'Invoice sent', 'invoice.partial': 'Invoice part paid', 'invoice.paid': 'Invoice paid', 'invoice.void': 'Invoice voided',
  'payment.received': 'Payment received', 'payment.made': 'Payment made', 'payment.voided': 'Payment voided',
  'po.draft': 'Purchase order drafted', 'po.pending': 'Purchase order sent for approval', 'po.approved': 'Purchase order approved',
  'po.rejected': 'Purchase order rejected', 'po.billed': 'Purchase order billed', 'po.received': 'Goods received',
  'request.draft': 'Request drafted', 'request.pending': 'Request sent for approval', 'request.approved': 'Request approved',
  'request.rejected': 'Request rejected', 'request.ordered': 'Request ordered', 'request.cancelled': 'Request cancelled',
  'bill.created': 'Bill drafted', 'bill.open': 'Bill approved', 'bill.partial': 'Bill part paid', 'bill.paid': 'Bill paid', 'bill.void': 'Bill voided',
  'job.completed': 'Job completed', 'job.cancelled': 'Job cancelled', 'job.invoiced': 'Job invoiced', 'stock.low': 'Stock ran low',
  'flow.request_drafted': 'Purchase request drafted for you (stock shortfall)', 'flow.bill_drafted': 'Bill drafted for you from the delivery',
  'flow.skipped': 'An automatic step was skipped',
};

type Trace = { focus: { kind: string; id: string }; nodes: any[]; events: any[] };

// The whole chain around one document: quote → order → invoice → payment, and request → PO → receipt → bill → payment.
export default function TraceChain({ kind, id, title = 'Where this came from and where it went' }: { kind: TraceKind; id: string; title?: string }) {
  const [trace, setTrace] = useState<Trace | null>(null);
  const [error, setError] = useState('');
  const [showEvents, setShowEvents] = useState(false);

  useEffect(() => {
    let live = true;
    setTrace(null);
    setError('');
    rpc<Trace>('core', 'trace', { p_kind: kind, p_id: id })
      .then((data) => live && setTrace(data))
      .catch((err) => live && setError(err.message || 'The chain could not be loaded'));
    return () => { live = false; };
  }, [kind, id]);

  if (error) return <p className="muted small">{error}</p>;
  if (!trace) return <SkeletonText lines={2} />;

  const flows = [
    { key: 'sell', name: 'Selling', nodes: trace.nodes.filter((n) => n.flow === 'sell') },
    { key: 'buy', name: 'Buying', nodes: trace.nodes.filter((n) => n.flow === 'buy') },
  ].filter((f) => f.nodes.length);
  const labelFor = (entity: string) => trace.nodes.find((n) => n.id === entity)?.label;

  return (
    <div className="stack">
      {title && <h2>{title}</h2>}
      {trace.nodes.length <= 1 && <p className="muted small">Nothing else is linked to this yet.</p>}
      {trace.nodes.length > 1 && flows.map((flow) => (
        <div key={flow.key} className={s.flow}>
          {flows.length > 1 && <span className={s.flowName}>{flow.name}</span>}
          <div className={s.chain}>
            {flow.nodes.map((node, i) => {
              const focus = node.kind === trace.focus.kind && node.id === trace.focus.id;
              const body = (
                <>
                  <span className={s.kind}>{KIND[node.kind] || node.kind}</span>
                  <span className={s.label} title={node.label}>{node.label}</span>
                  <span className={s.meta}>
                    {node.status && <StatusPill status={node.status} />}
                    {node.amount != null && Number(node.amount) !== 0 && <span>{money(node.amount, node.currency)}</span>}
                    {node.date && <span>{formatDate(node.date)}</span>}
                    {node.auto && <span className={s.auto}>Made for you</span>}
                  </span>
                </>
              );
              return (
                <div key={`${node.kind}-${node.id}`} className={s.step}>
                  {i > 0 && <span className={s.arrow} aria-hidden>→</span>}
                  {node.href && !focus
                    ? <Link className={s.node} href={node.href}>{body}</Link>
                    : <div className={`${s.node} ${focus ? s.focus : ''}`} aria-current={focus ? 'true' : undefined}>{body}</div>}
                </div>
              );
            })}
          </div>
        </div>
      ))}
      {trace.events.length > 0 && (
        <>
          <button className={`small ${s.toggle}`} onClick={() => setShowEvents(!showEvents)} aria-expanded={showEvents}>
            {showEvents ? 'Hide what happened' : `What happened (${trace.events.length})`}
          </button>
          {showEvents && (
            <ul className={s.events}>
              {trace.events.map((event, i) => (
                <li key={i}>
                  <time dateTime={event.at}>{new Date(event.at).toLocaleString()}</time>
                  <span>{EVENT[event.type] || event.type}{labelFor(event.entity_id) ? ` · ${labelFor(event.entity_id)}` : ''}</span>
                </li>
              ))}
            </ul>
          )}
        </>
      )}
    </div>
  );
}

// A small "Trace" button for table rows that opens the chain in a dialog.
export function TraceButton({ kind, id, label }: { kind: TraceKind; id: string; label: string }) {
  const [open, setOpen] = useState(false);
  return (
    <>
      <button className="small" onClick={() => setOpen(true)}>Trace</button>
      {open && (
        <Modal title={`Trace ${label}`} onClose={() => setOpen(false)}>
          <TraceChain kind={kind} id={id} title="" />
        </Modal>
      )}
    </>
  );
}
