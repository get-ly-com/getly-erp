import { useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import { Card, Stat, Table, TableRow } from '@/components/FinanceKit';
import Button from '@/components/Button';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { rpc } from '@/lib/db';
import { money } from '@/lib/treasury';
import s from '@/styles/supply-chain.module.css';

export default function SupplyChainInvoicing() {
  return <AppShell><InvoicingApp /></AppShell>;
}

const TITLE = 'Invoice Financing';
const LINE = 'Submit invoices for instant financing. Get paid in 2 days instead of 60.';

function InvoicingApp() {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [invoices, setInvoices] = useState<any[]>([]);
  const [networks, setNetworks] = useState<any[]>([]);
  const [pools, setPools] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [selectedNetwork, setSelectedNetwork] = useState<string>('');
  const [showNewInvoice, setShowNewInvoice] = useState(false);

  // Form state for new invoice
  const [formData, setFormData] = useState({
    supplier_id: '',
    invoice_number: '',
    invoice_date: new Date().toISOString().split('T')[0],
    due_date: new Date(Date.now() + 60 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
    net_amount: '',
    tax_amount: '0',
    po_number: ''
  });

  const load = useCallback(async () => {
    try {
      setLoading(true);
      const [invs, nets, pls] = await Promise.all([
        rpc<any[]>('supply_chain', 'get_invoices', { p_limit: 50 }).catch(() => []),
        rpc<any[]>('supply_chain', 'get_networks', { p_limit: 20 }).catch(() => []),
        rpc<any[]>('supply_chain', 'get_finance_pools', { p_limit: 20 }).catch(() => [])
      ]);

      setInvoices(invs || []);
      setNetworks(nets || []);
      setPools(pls || []);

      if (nets && nets.length > 0) {
        setSelectedNetwork(nets[0].id);
      }
      setError('');
    } catch (err: any) {
      setError(err.message || 'Failed to load invoicing data');
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { load(); }, [load]);

  const handleSubmitInvoice = async (e: React.FormEvent) => {
    e.preventDefault();

    if (!selectedNetwork || !formData.net_amount) {
      toast.error('Please fill in required fields');
      return;
    }

    try {
      const result = await rpc('supply_chain', 'submit_invoice_for_financing', {
        p_network_id: selectedNetwork,
        p_invoice_number: formData.invoice_number,
        p_invoice_date: formData.invoice_date,
        p_due_date: formData.due_date,
        p_net_amount: formData.net_amount,
        p_tax_amount: formData.tax_amount || 0,
        p_po_number: formData.po_number
      });

      toast.success('Invoice submitted for financing');
      setShowNewInvoice(false);
      setFormData({
        supplier_id: '',
        invoice_number: '',
        invoice_date: new Date().toISOString().split('T')[0],
        due_date: new Date(Date.now() + 60 * 24 * 60 * 60 * 1000).toISOString().split('T')[0],
        net_amount: '',
        tax_amount: '0',
        po_number: ''
      });
      load();
    } catch (err: any) {
      toast.error('Failed to submit invoice', { detail: err.message });
    }
  };

  const handleAutoMatch = async () => {
    if (!selectedNetwork) {
      toast.error('Please select a network');
      return;
    }

    try {
      const result = await rpc('supply_chain', 'auto_match_invoices_to_pool', {
        p_network_id: selectedNetwork
      });

      toast.success(`Matched ${result.matched_invoices} invoices to pool`);
      load();
    } catch (err: any) {
      toast.error('Failed to match invoices', { detail: err.message });
    }
  };

  const getStatusColor = (status: string) => {
    switch (status) {
      case 'financed': return '#10b981';
      case 'approved': return '#3b82f6';
      case 'paid': return '#8b5cf6';
      case 'pending': return '#f59e0b';
      default: return '#6b7280';
    }
  };

  if (error) {
    return (
      <div className={s.page}>
        <div className={s.header}>
          <h1>{TITLE}</h1>
          <p className={s.line}>{LINE}</p>
        </div>
        <ErrorNotice title="Failed to load" message={error} onRetry={load} />
      </div>
    );
  }

  const selectedNetworkObj = networks.find(n => n.id === selectedNetwork);
  const networkInvoices = invoices.filter(i => i.network_id === selectedNetwork);
  const stats = {
    pending: networkInvoices.filter(i => i.status === 'pending').length,
    financed: networkInvoices.filter(i => i.status === 'financed').length,
    paid: networkInvoices.filter(i => i.status === 'paid').length,
    totalAmount: networkInvoices.reduce((sum, i) => sum + Number(i.net_amount || 0), 0)
  };

  return (
    <div className={s.page}>
      <div className={s.header}>
        <div>
          <h1>{TITLE}</h1>
          <p className={s.line}>{LINE}</p>
        </div>
        {canEdit && (
          <Button
            onClick={() => setShowNewInvoice(true)}
            variant="primary"
          >
            + Submit Invoice
          </Button>
        )}
      </div>

      {/* Network selector */}
      {networks.length > 0 && (
        <div className={s.selector}>
          <label>Supply Chain Network</label>
          <select
            value={selectedNetwork}
            onChange={(e) => setSelectedNetwork(e.target.value)}
            disabled={!canEdit}
          >
            {networks.map(n => (
              <option key={n.id} value={n.id}>{n.name}</option>
            ))}
          </select>
        </div>
      )}

      {/* Stats */}
      <div className={s.stats}>
        <Stat label="Pending Review" value={stats.pending} />
        <Stat label="Financed Invoices" value={stats.financed} />
        <Stat label="Paid" value={stats.paid} />
        <Stat label="Total Value" value={money(stats.totalAmount, 'USD')} />
      </div>

      {/* New invoice form */}
      {showNewInvoice && canEdit && (
        <Card className={s.form}>
          <h3>Submit New Invoice</h3>
          <form onSubmit={handleSubmitInvoice}>
            <div className={s.formRow}>
              <label>
                Invoice Number*
                <input
                  type="text"
                  value={formData.invoice_number}
                  onChange={(e) => setFormData({...formData, invoice_number: e.target.value})}
                  required
                />
              </label>
              <label>
                PO Number
                <input
                  type="text"
                  value={formData.po_number}
                  onChange={(e) => setFormData({...formData, po_number: e.target.value})}
                />
              </label>
            </div>

            <div className={s.formRow}>
              <label>
                Invoice Date*
                <input
                  type="date"
                  value={formData.invoice_date}
                  onChange={(e) => setFormData({...formData, invoice_date: e.target.value})}
                  required
                />
              </label>
              <label>
                Due Date*
                <input
                  type="date"
                  value={formData.due_date}
                  onChange={(e) => setFormData({...formData, due_date: e.target.value})}
                  required
                />
              </label>
            </div>

            <div className={s.formRow}>
              <label>
                Amount (Net)*
                <input
                  type="number"
                  step="0.01"
                  value={formData.net_amount}
                  onChange={(e) => setFormData({...formData, net_amount: e.target.value})}
                  required
                />
              </label>
              <label>
                Tax Amount
                <input
                  type="number"
                  step="0.01"
                  value={formData.tax_amount}
                  onChange={(e) => setFormData({...formData, tax_amount: e.target.value})}
                />
              </label>
            </div>

            <div className={s.formActions}>
              <Button type="submit" variant="primary">Submit Invoice</Button>
              <Button
                type="button"
                variant="secondary"
                onClick={() => setShowNewInvoice(false)}
              >
                Cancel
              </Button>
            </div>
          </form>
        </Card>
      )}

      {/* Invoices table */}
      {networkInvoices.length === 0 ? (
        <EmptyState
          title="No invoices yet"
          message="Submit invoices for instant financing to accelerate payments and unlock working capital."
          action={canEdit ? { label: 'Submit Your First Invoice', onClick: () => setShowNewInvoice(true) } : undefined}
        />
      ) : (
        <Card>
          <div className={s.tableHeader}>
            <h3>Invoices</h3>
            {canEdit && (
              <Button
                onClick={handleAutoMatch}
                variant="secondary"
                size="small"
              >
                Auto-Match to Pool
              </Button>
            )}
          </div>
          <Table>
            <thead>
              <tr>
                <th>Invoice #</th>
                <th>Supplier</th>
                <th>Amount</th>
                <th>Due Date</th>
                <th>Status</th>
                <th>Discount</th>
                <th>Action</th>
              </tr>
            </thead>
            <tbody>
              {networkInvoices.map(inv => (
                <tr key={inv.id}>
                  <td>{inv.invoice_number}</td>
                  <td>{inv.supplier_name || '-'}</td>
                  <td>{money(Number(inv.net_amount), 'USD')}</td>
                  <td>{new Date(inv.due_date).toLocaleDateString()}</td>
                  <td>
                    <span
                      className={s.badge}
                      style={{ backgroundColor: getStatusColor(inv.status) }}
                    >
                      {inv.status}
                    </span>
                  </td>
                  <td>{inv.finance_discount_rate ? `${inv.finance_discount_rate}%` : '-'}</td>
                  <td>
                    {inv.status === 'pending' && canEdit && (
                      <Button
                        size="small"
                        variant="secondary"
                        onClick={() => console.log('View invoice', inv.id)}
                      >
                        Review
                      </Button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </Table>
        </Card>
      )}
    </div>
  );
}
