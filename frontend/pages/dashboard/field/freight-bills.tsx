import { useState } from 'react';
import AppShell from '@/components/AppShell';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import FieldNav from '@/components/FieldNav';
import { useRpc } from '@/components/RetailKit';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { call, ConfirmButton, FormButton, Table } from '@/components/ToolKit';
import { formatDate, money } from '@/lib/api';

// Freight bill audit (8211): each carrier bill is checked against the agreed rate card before it is paid.
export default function FreightBills() {
  return <AppShell><BillsApp /></AppShell>;
}

const VERDICT: Record<string, string> = {
  ok: 'Matches', duplicate: 'Already entered', no_rate: 'No rate to check', overcharged: 'Overcharged', weight: 'Weight too high'
};
const STATUS: Record<string, string> = { open: 'To check', approved: 'Approved to pay', disputed: 'Disputed' };

function BillsApp() {
  const { data, error, reload } = useRpc<any>('field', 'lg_bills_overview');
  const [show, setShow] = useState<'flagged' | 'open' | 'all'>('flagged');
  const bills = (data?.bills || []).filter((b: any) => show === 'all' || (b.status === 'open' && (show === 'open' || b.verdict !== 'ok')));
  const carriers = data?.carriers || [];
  const trips = data?.trips || [];
  return (
    <div className="stack">
      <FieldNav />
      <div className="page-head"><div><h1>Freight bill check</h1>
        <p className="muted">Enter each carrier bill and we compare it with the price you agreed. Duplicates, overcharges and extra weight are flagged before you pay.</p></div>
        {data && (
          <FormButton label="Enter a bill" title="Enter a carrier bill" okText="Bill checked" primary disabled={!carriers.length}
            fields={[
              { key: 'carrier_id', label: 'Carrier', type: 'select', required: true, options: carriers.map((c: any) => ({ value: c.id, label: c.name })) },
              { key: 'bill_no', label: 'Their bill number', required: true }, { key: 'bill_date', label: 'Bill date', type: 'date' },
              { key: 'trip_id', label: 'Our trip (optional)', type: 'select', options: [{ value: '', label: 'Not linked' }, ...trips.map((t: any) => ({ value: t.id, label: t.label }))] },
              { key: 'origin_zone', label: 'From zone' }, { key: 'dest_zone', label: 'To zone' },
              { key: 'weight_kg', label: 'Weight charged (kg)', type: 'number', step: '0.1' }, { key: 'volume_m3', label: 'Volume charged (m³)', type: 'number', step: '0.01' },
              { key: 'billed', label: 'Amount billed', type: 'number', step: '0.01', required: true }]}
            initial={{ carrier_id: carriers[0]?.id || '', trip_id: '' }}
            run={(v) => call('field', 'lg_save_bill', { p_data: v })}
            onDone={(r) => { reload(); if (r?.verdict && r.verdict !== 'ok') toast.error(VERDICT[r.verdict], { detail: r.why }); }} />
        )}
      </div>
      <ErrorNotice message={error} onRetry={reload} />
      {!data && !error && <SkeletonTable rows={4} columns={5} />}
      {data && !carriers.length && <EmptyState icon="invoice" title="Add a carrier first" line="Bills are checked against each carrier's rate card. Set those up under Carrier rates." />}
      {data && carriers.length > 0 && (
        <>
          <div className="row">
            <div className="card"><span className="muted small">Waiting to check</span><div><strong>{data.totals?.open ?? 0}</strong></div></div>
            <div className="card"><span className="muted small">Flagged</span><div><strong>{data.totals?.flagged ?? 0}</strong></div></div>
            <div className="card"><span className="muted small">Money at risk</span><div><strong>{money(data.totals?.at_risk ?? 0)}</strong></div></div>
          </div>
          <div className="row" role="group" aria-label="Show">
            {([['flagged', 'Flagged'], ['open', 'All to check'], ['all', 'Everything']] as const).map(([k, l]) => (
              <button key={k} className={show === k ? 'primary small' : 'small'} onClick={() => setShow(k)}>{l}</button>))}
          </div>
          <div className="card">
            <Table search="Search bills" rows={bills} empty={show === 'flagged' ? 'Nothing flagged. Every open bill matches its rate card.' : 'No bills here.'} cols={[
              ['carrier', 'Carrier'], ['bill_no', 'Bill'], ['bill_date', 'Date', (r) => formatDate(r.bill_date), true],
              ['billed', 'Billed', (r) => money(r.billed)], ['expected', 'Agreed price', (r) => (r.expected != null ? money(r.expected) : '-'), true],
              ['verdict', 'Check', (r) => <span className="badge">{VERDICT[r.verdict]}</span>],
              ['why', 'Why?', (r) => <span className="muted small">{r.why}</span>, true],
              ['status', 'Status', (r) => <span>{STATUS[r.status]}{r.status_note ? <span className="muted small"> · {r.status_note}</span> : null}</span>]]}
              actions={(r) => r.status !== 'open' ? null : (
                <span className="row">
                  <ConfirmButton label="Approve" confirm={r.verdict === 'ok' ? undefined : `This bill is flagged: ${r.why} Approve it anyway?`} okText="Approved to pay"
                    run={() => call('field', 'lg_set_bill_status', { p_id: r.id, p_status: 'approved', p_note: null })} onDone={reload} />
                  <FormButton label="Dispute" title="Dispute this bill" okText="Marked as disputed" fields={[{ key: 'note', label: 'Why are you disputing it?', type: 'textarea', required: true }]}
                    initial={{ note: r.verdict !== 'ok' ? r.why : '' }}
                    run={(v) => call('field', 'lg_set_bill_status', { p_id: r.id, p_status: 'disputed', p_note: v.note })} onDone={reload} />
                </span>
              )} />
          </div>
        </>
      )}
    </div>
  );
}
