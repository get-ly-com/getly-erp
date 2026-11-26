import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import { PageHead } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import Drawer from '@/components/Drawer';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api, formatDate, money } from '@/lib/api';
import useSubmit from '@/lib/useSubmit';
import { rpc } from '@/lib/db';
import k from '@/styles/accounting.module.css';

interface PaymentTerm {
  id: string;
  vendor_id: string;
  vendor_name: string;
  term_code: string;
  description: string;
  net_days: number;
  discount_percent?: number;
  discount_days?: number;
  is_active: boolean;
  notes?: string;
}

interface DiscountSchedule {
  id: string;
  payment_term_id: string;
  discount_tier: number;
  discount_percent: number;
  payment_days: number;
  min_amount?: number;
  created_at: string;
}

export default function PaymentTerms() {
  return <AppShell><PaymentTermsApp /></AppShell>;
}

function PaymentTermsApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [vendors, setVendors] = useState<any[]>([]);
  const [terms, setTerms] = useState<PaymentTerm[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<PaymentTerm | null>(null);
  const [viewing, setViewing] = useState<PaymentTerm | null>(null);
  const [showNew, setShowNew] = useState(false);
  const { busy, run } = useSubmit();

  useEffect(() => {
    loadData();
  }, []);

  const loadData = async () => {
    try {
      setLoading(true);
      const [vendorRows, termRows] = await Promise.all([
        rpc<any[]>('accounting', 'vendor_list').then((r) => r || []),
        rpc<any[]>('accounting', 'payment_terms_list').then((r) => r || []).catch(() => [])
      ]);
      setVendors(vendorRows);
      setTerms(termRows);
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  const standardTerms = [
    { code: 'COD', description: 'Cash on Delivery', net_days: 0, discount_percent: 0 },
    { code: '1/10 NET 30', description: '1% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 1, discount_days: 10 },
    { code: '2/10 NET 30', description: '2% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 2, discount_days: 10 },
    { code: '3/10 NET 30', description: '3% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 3, discount_days: 10 },
    { code: 'NET 15', description: 'Payment due in 15 days', net_days: 15, discount_percent: 0 },
    { code: 'NET 30', description: 'Payment due in 30 days', net_days: 30, discount_percent: 0 },
    { code: 'NET 45', description: 'Payment due in 45 days', net_days: 45, discount_percent: 0 },
    { code: 'NET 60', description: 'Payment due in 60 days', net_days: 60, discount_percent: 0 },
    { code: 'NET 90', description: 'Payment due in 90 days', net_days: 90, discount_percent: 0 },
  ];

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title="Payment Terms"
        line="Manage payment terms and discount schedules for your suppliers. Use standard terms or create custom ones."
      >
        {canEdit && <button className="primary" onClick={() => setShowNew(true)}>New term</button>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={loadData} />}

      {!loading && terms.length === 0 && (
        <div className="card">
          <div className={k.empty}>
            <div className={k.emptyHead}>
              <h3>Set up payment terms</h3>
              <p>Create payment terms for vendors with early-pay discounts. Use standard terms like 2/10 NET 30 (2% discount if paid in 10 days, otherwise net 30) or custom schedules.</p>
            </div>
            {canEdit && (
              <div className={k.emptyActions}>
                <button className="primary" onClick={() => setShowNew(true)}>Create first term</button>
              </div>
            )}
          </div>
        </div>
      )}

      {!loading && terms.length > 0 && (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <th>Term</th>
                <th>Vendors</th>
                <th className="num">Net days</th>
                <th className="num">Early pay discount</th>
                <th style={{ width: '1%' }}>Status</th>
                <th style={{ width: '1%' }} />
              </tr>
            </thead>
            <tbody>
              {terms.filter(t => t.is_active).map((term) => {
                const using = vendors.filter(v => v.payment_term_id === term.id).length;
                return (
                  <tr key={term.id} onClick={() => setViewing(term)} style={{ cursor: 'pointer' }}>
                    <td>
                      <span className={k.title}>{term.term_code}</span>
                      <span className={k.sub}>{term.description}</span>
                    </td>
                    <td>{using}</td>
                    <td className="num">{term.net_days} days</td>
                    <td className="num">
                      {term.discount_percent ? `${term.discount_percent}% in ${term.discount_days} days` : 'None'}
                    </td>
                    <td><span className="badge">Active</span></td>
                    <td>
                      {canEdit && (
                        <button
                          type="button"
                          className="small"
                          onClick={(e) => {
                            e.stopPropagation();
                            setEditing(term);
                          }}
                        >
                          Edit
                        </button>
                      )}
                    </td>
                  </tr>
                );
              })}
            </tbody>
          </table>
        </div>
      )}

      {!loading && terms.some(t => !t.is_active) && (
        <details className="card">
          <summary>Inactive terms ({terms.filter(t => !t.is_active).length})</summary>
          <div className="table-wrap">
            <table>
              <tbody>
                {terms.filter(t => !t.is_active).map((term) => (
                  <tr key={term.id}>
                    <td>{term.term_code}</td>
                    <td className={k.sub}>{term.description}</td>
                    <td className="num">{term.net_days} days</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        </details>
      )}

      {editing && (
        <PaymentTermForm
          term={editing}
          onClose={() => setEditing(null)}
          onSaved={async () => {
            setEditing(null);
            await loadData();
            toast.success('Saved', { detail: `${editing.term_code} updated` });
          }}
        />
      )}

      {viewing && !editing && (
        <Drawer
          open={!!viewing}
          title={viewing.term_code}
          onClose={() => setViewing(null)}
          footer={
            canEdit && (
              <button className="primary" onClick={() => { setEditing(viewing); setViewing(null); }}>
                Edit term
              </button>
            )
          }
        >
          <dl className="stack">
            <div>
              <dt className="muted small">Description</dt>
              <dd>{viewing.description}</dd>
            </div>
            <div>
              <dt className="muted small">Net days</dt>
              <dd>{viewing.net_days} days</dd>
            </div>
            {viewing.discount_percent ? (
              <>
                <div>
                  <dt className="muted small">Early payment discount</dt>
                  <dd>{viewing.discount_percent}% if paid within {viewing.discount_days} days</dd>
                </div>
                <div>
                  <dt className="muted small">Discount window</dt>
                  <dd>Days 1-{viewing.discount_days}</dd>
                </div>
              </>
            ) : (
              <div>
                <dt className="muted small">Discount</dt>
                <dd className="muted">None</dd>
              </div>
            )}
            {viewing.notes && (
              <div>
                <dt className="muted small">Notes</dt>
                <dd>{viewing.notes}</dd>
              </div>
            )}
            <div>
              <dt className="muted small">Status</dt>
              <dd>
                <span className={`badge ${viewing.is_active ? 'accent' : 'muted'}`}>
                  {viewing.is_active ? 'Active' : 'Inactive'}
                </span>
              </dd>
            </div>
          </dl>
        </Drawer>
      )}

      {showNew && (
        <StandardTermsModal
          onSelect={(std) => {
            setShowNew(false);
            setEditing({
              id: '',
              vendor_id: '',
              vendor_name: '',
              term_code: std.code,
              description: std.description,
              net_days: std.net_days,
              discount_percent: std.discount_percent,
              discount_days: std.discount_days,
              is_active: true,
              notes: ''
            });
          }}
          onClose={() => setShowNew(false)}
        />
      )}
    </div>
  );
}

function StandardTermsModal({ onSelect, onClose }: { onSelect: (term: any) => void; onClose: () => void }) {
  const standardTerms = [
    { code: 'COD', description: 'Cash on Delivery', net_days: 0, discount_percent: 0 },
    { code: '1/10 NET 30', description: '1% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 1, discount_days: 10 },
    { code: '2/10 NET 30', description: '2% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 2, discount_days: 10 },
    { code: '3/10 NET 30', description: '3% discount if paid in 10 days, net 30 days', net_days: 30, discount_percent: 3, discount_days: 10 },
    { code: 'NET 15', description: 'Payment due in 15 days', net_days: 15, discount_percent: 0 },
    { code: 'NET 30', description: 'Payment due in 30 days', net_days: 30, discount_percent: 0 },
    { code: 'NET 45', description: 'Payment due in 45 days', net_days: 45, discount_percent: 0 },
    { code: 'NET 60', description: 'Payment due in 60 days', net_days: 60, discount_percent: 0 },
    { code: 'NET 90', description: 'Payment due in 90 days', net_days: 90, discount_percent: 0 },
  ];

  return (
    <Modal title="Choose a payment term" onClose={onClose}>
      <div className="stack">
        <div>
          <h2>Choose a payment term</h2>
          <p className="muted">Select a standard term or create a custom one.</p>
        </div>
        <div className="table-wrap">
          <table>
            <tbody>
              {standardTerms.map((term) => (
                <tr key={term.code} onClick={() => onSelect(term)} style={{ cursor: 'pointer' }}>
                  <td>
                    <strong>{term.code}</strong>
                    <span className={`${k.sub}`}>{term.description}</span>
                  </td>
                  <td className="num">
                    {term.discount_percent > 0 && (
                      <span className="badge accent">{term.discount_percent}% discount</span>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
        <button type="button" onClick={onClose} className="secondary">
          Cancel
        </button>
      </div>
    </Modal>
  );
}

function PaymentTermForm({ term, onClose, onSaved }: { term: PaymentTerm; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState(term);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const handleSubmit = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        if (form.id) {
          await rpc('accounting', 'payment_term_save', { p_data: form });
        } else {
          await rpc('accounting', 'payment_term_save', { p_data: form });
        }
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={term.id ? 'Edit payment term' : 'New payment term'} onClose={onClose}>
      <form onSubmit={handleSubmit} className="stack">
        <div>
          <h2>{term.id ? 'Edit payment term' : 'New payment term'}</h2>
        </div>

        {error && <div className="card error">{error}</div>}

        <div>
          <label>
            <span className="sr-only">Term code</span>
            <input
              type="text"
              placeholder="2/10 NET 30"
              value={form.term_code}
              onChange={(e) => setForm({ ...form, term_code: e.target.value })}
              required
            />
          </label>
        </div>

        <div>
          <label>
            <span className="sr-only">Description</span>
            <textarea
              placeholder="Description of this payment term"
              value={form.description}
              onChange={(e) => setForm({ ...form, description: e.target.value })}
              required
            />
          </label>
        </div>

        <div>
          <label>
            <span className="sr-only">Net days</span>
            <input
              type="number"
              placeholder="Net days (e.g., 30)"
              value={form.net_days}
              onChange={(e) => setForm({ ...form, net_days: Number(e.target.value) })}
              min="0"
              required
            />
          </label>
        </div>

        <div>
          <label>
            <span className="sr-only">Early payment discount %</span>
            <input
              type="number"
              placeholder="Early payment discount % (optional)"
              value={form.discount_percent || ''}
              onChange={(e) => setForm({ ...form, discount_percent: e.target.value ? Number(e.target.value) : undefined })}
              min="0"
              max="100"
              step="0.1"
            />
          </label>
        </div>

        {form.discount_percent ? (
          <div>
            <label>
              <span className="sr-only">Discount days</span>
              <input
                type="number"
                placeholder="Days to qualify for discount"
                value={form.discount_days || ''}
                onChange={(e) => setForm({ ...form, discount_days: e.target.value ? Number(e.target.value) : undefined })}
                min="1"
                required
              />
            </label>
          </div>
        ) : null}

        <div>
          <label>
            <span className="sr-only">Notes</span>
            <textarea
              placeholder="Additional notes (optional)"
              value={form.notes || ''}
              onChange={(e) => setForm({ ...form, notes: e.target.value })}
            />
          </label>
        </div>

        <div className="row">
          <button type="button" className="secondary" onClick={onClose}>
            Cancel
          </button>
          <button type="submit" className="primary" disabled={busy}>
            {busy ? 'Saving...' : 'Save term'}
          </button>
        </div>
      </form>
    </Modal>
  );
}
