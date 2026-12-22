import { useEffect, useState } from 'react';
import { useRecordFields } from '@/components/RecordCustomFields';
import { formatDate } from '@/lib/api';
import { rpc } from '@/lib/db';

// Extra detail in a purchase order's side panel: who approved it, what the supplier answered, custom fields and tags.

export type ApprovalState = {
  status: string;
  approver: 'manager' | 'owner' | 'both';
  from_amount: number | null;
  needs_signature: boolean;
  need: 'manager' | 'owner' | null;
  block: string | null;
  approvals: {
    name: string | null;
    role: string;
    approved: boolean;
    note: string | null;
    signature: string | null;
    at: string;
  }[];
};
type Answer = {
  po_id: string;
  ack_status: string;
  viewed_at: string | null;
  supplier_note: string | null;
  confirmed_ship: string | null;
  late: boolean | null;
  invoice_ref: string | null;
};

const ANSWER: Record<string, string> = {
  sent: 'Waiting for the supplier',
  accepted: 'Supplier accepted',
  rejected: 'Supplier turned it down',
  changes_proposed: 'Supplier proposed changes',
};

export const loadApproval = (orderId: string) =>
  rpc<ApprovalState>('accounting', 'order_approval_state', { p_order: orderId });

function Approvals({ orderId, status }: { orderId: string; status: string }) {
  const [state, setState] = useState<ApprovalState | null>(null);
  useEffect(() => {
    let live = true;
    loadApproval(orderId)
      .then((row) => {
        if (live) setState(row);
      })
      .catch(() => {
        if (live) setState(null);
      });
    return () => {
      live = false;
    };
  }, [orderId, status]);
  if (!state || (!state.approvals.length && !state.need)) return null;
  return (
    <section>
      <h3 className="small">Approval</h3>
      {state.approvals.map((a) => (
        <div key={a.at} style={{ marginBottom: 8 }}>
          <span>
            {a.approved ? 'Approved' : 'Rejected'} by {a.name || 'a former member'}, {formatDate(a.at)}
          </span>
          {a.note && <div className="muted small wrap">{a.note}</div>}
          {a.signature && (
            <img
              src={a.signature}
              alt={`Signature of ${a.name || 'the approver'}`}
              style={{ display: 'block', maxHeight: 60, maxWidth: 220, background: '#fff' }}
            />
          )}
        </div>
      ))}
      {state.need && (
        <p className="muted small">
          Waiting for{' '}
          {state.need === 'owner'
            ? 'the owner'
            : state.approvals.length
              ? 'a second owner or admin'
              : 'an owner or admin'}
          {state.needs_signature ? ', with a signature' : ''}.
        </p>
      )}
    </section>
  );
}

function SupplierAnswer({ orderId }: { orderId: string }) {
  const [answer, setAnswer] = useState<Answer | null>(null);
  useEffect(() => {
    let live = true;
    rpc<Answer[]>('procure', 'po_ack_overview')
      .then((rows) => {
        if (live) setAnswer((rows || []).find((row) => row.po_id === orderId) || null);
      })
      .catch(() => {
        if (live) setAnswer(null);
      });
    return () => {
      live = false;
    };
  }, [orderId]);
  if (!answer || !ANSWER[answer.ack_status]) return null;
  return (
    <section>
      <h3 className="small">Supplier</h3>
      <p>
        {ANSWER[answer.ack_status]}
        {answer.ack_status === 'sent'
          ? answer.viewed_at
            ? `, opened ${formatDate(answer.viewed_at)}`
            : ', not opened yet'
          : ''}
        {answer.confirmed_ship &&
          `, ships ${formatDate(answer.confirmed_ship)}${answer.late ? ' (later than you wanted)' : ''}`}
      </p>
      {answer.supplier_note && <p className="muted small wrap">{answer.supplier_note}</p>}
      {answer.invoice_ref && <p className="muted small">Their invoice: {answer.invoice_ref}</p>}
    </section>
  );
}

function CustomFieldValues({ orderId }: { orderId: string }) {
  const { fields, values } = useRecordFields('purchase_order', orderId);
  const filled = fields.filter((f) => values[f.id]);
  if (!filled.length) return null;
  const show = (kind: string, value: string) =>
    kind === 'yes_no' ? (value === 'true' ? 'Yes' : 'No') : kind === 'date' ? formatDate(value) : value;
  return (
    <section>
      {filled.map((f) => (
        <p key={f.id} className="wrap">
          <span className="muted">{f.label}:</span> {show(f.kind, values[f.id])}
        </p>
      ))}
    </section>
  );
}

export default function OrderPanel({ order }: { order: any }) {
  const facts: [string, string | null][] = [
    ['Deliver to', order.ship_to],
    ['Payment terms', order.payment_terms],
    ['Delivery terms', [order.incoterm, order.incoterm_place].filter(Boolean).join(' ')],
  ];
  const sent = ['approved', 'billed'].includes(order.status);
  return (
    <div className="stack" style={{ gap: 12 }}>
      {facts.some(([, value]) => value) && (
        <section>
          {facts
            .filter(([, value]) => value)
            .map(([label, value]) => (
              <p key={label} className="wrap">
                <span className="muted">{label}:</span> {value}
              </p>
            ))}
        </section>
      )}
      {order.tags?.length > 0 && (
        <p>
          {order.tags.map((tag: string) => (
            <span key={tag} className="badge" style={{ marginRight: 6 }}>
              {tag}
            </span>
          ))}
        </p>
      )}
      <CustomFieldValues orderId={order.id} />
      <Approvals orderId={order.id} status={order.status} />
      {sent && <SupplierAnswer orderId={order.id} />}
    </div>
  );
}
