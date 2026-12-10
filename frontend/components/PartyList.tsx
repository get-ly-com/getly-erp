import type React from 'react';
import Link from 'next/link';
import { FormEvent, useEffect, useState } from 'react';
import { Amount, Avatar, DrawerHero, Facts, PageHead, SortTh, StatusPill, rowOpener, styles, useSort } from '@/components/AccountingKit';
import AccountingNav from '@/components/AccountingNav';
import Attachments from '@/components/Attachments';
import { useAccount } from '@/components/AppShell';
import Drawer from '@/components/Drawer';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { api } from '@/lib/api';
import { rpc } from '@/lib/db';
import { ListFieldCells, ListFieldHeads, RecordFieldInputs, useListFields, useRecordFields } from '@/components/RecordCustomFields';
import useSubmit from '@/lib/useSubmit';
import { OriginBadge, useOrigins } from '@/components/OriginBadge';

const blank = { name: '', email: '', phone: '', address: '', tax_number: '', credit_limit: '' };

export const overLimit = (row: any) => row?.credit_limit != null && Number(row.balance || 0) > Number(row.credit_limit);
export const saveCreditLimit = (customer: string, value: unknown) => {
  const text = String(value ?? '').replace(/[,\s]/g, '');
  const limit = text === '' ? null : Number(text);
  if (limit !== null && (Number.isNaN(limit) || limit < 0)) throw new Error(`The credit limit "${value}" isn't a number of zero or more`);
  return rpc('accounting', 'customer_set_credit_limit', { p_customer: customer, p_limit: limit });
};

// `noun` stays 'customer'/'vendor' and drives all behavior (credit limits, invoices vs bills).
// `label`/`labelPlural` are display-only, so a clinic can see "Patient"/"Patients" here while the
// logic underneath still treats them exactly like any other customer.
type Props = { title: string; noun: string; label?: string; labelPlural?: string; path: string; balanceLabel: string; statementPath?: string };

const settled = (value: unknown) => Math.round(Number(value || 0) * 100) === 0;

export default function PartyList({ title, noun, label, labelPlural, path, balanceLabel, statementPath }: Props) {
  const account = useAccount();
  const canEdit = account?.canEdit !== false;
  const [rows, setRows] = useState<any[]>([]);
  const listFields = useListFields(noun === 'customer' ? 'customer' : 'vendor', rows.map((r) => r.id));
  const origins = useOrigins(noun === 'customer' ? 'customer' : 'vendor', rows.map((r) => r.id));
  const [loading, setLoading] = useState(true);
  const [error, setError] = useState('');
  const [form, setForm] = useState<any>(null);
  const [openId, setOpenId] = useState('');
  const isCustomer = noun === 'customer';
  const documents = isCustomer ? 'invoices' : 'bills';
  const singular = label || (isCustomer ? 'Customer' : 'Vendor');
  const plural = labelPlural || `${singular}s`;
  const lower = singular.toLowerCase();

  const load = async () => {
    try {
      setRows(await api.get(path));
      setError('');
    } catch (err: any) {
      setError(err.message);
    } finally {
      setLoading(false);
    }
  };

  useEffect(() => {
    load();
  }, []);

  const { busy, run: once } = useSubmit();
  const setActive = (row: any, is_active: boolean, undoing = false): Promise<unknown> => once(async () => {
    try {
      await api.put(`${path}/${row.id}`, { is_active });
      await load();
      if (undoing) {
        toast.info(is_active ? `${row.name} is active again` : `${row.name} is inactive again`);
      } else {
        toast.success(is_active ? `${row.name} reactivated` : `${row.name} deactivated`, {
          detail: is_active ? `You can pick them on new ${documents} again.` : `Their history stays. They just drop out of new ${documents}.`,
          action: { label: 'Undo', onClick: () => { setActive(row, !is_active, true); } }
        });
      }
    } catch (err: any) {
      setError(err.message);
    }
  });

  const edit = (row: any) => setForm({ ...row, email: row.email || '', phone: row.phone || '', address: row.address || '', credit_limit: row.credit_limit ?? '' });
  const over = isCustomer ? rows.filter(overLimit) : [];
  const open = rows.find((row) => row.id === openId);
  const owing = rows.filter((row) => !settled(row.balance));
  const total = rows.reduce((sum, row) => sum + Number(row.balance || 0), 0);
  const partySortValue = (row: any, key: string): any => {
    if (key === 'name') return row.name || '';
    if (key === 'email') return row.email || '';
    if (key === 'phone') return row.phone || '';
    if (key === 'credit_limit') return row.credit_limit != null ? Number(row.credit_limit) : null;
    if (key === 'balance') return Number(row.balance || 0);
    return null;
  };
  const { sorted: rowsSorted, sort: partySort, toggle: togglePartySort } = useSort(rows, partySortValue);

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead
        title={title}
        line={rows.length > 0 ? (isCustomer ? `${owing.length} of ${rows.length} owe you money${over.length ? `, ${over.length} over their credit limit` : ''}` : `You owe ${owing.length} of ${rows.length}`) : undefined}
      >
        <button className="primary" onClick={() => setForm(blank)}>New {lower}</button>
      </PageHead>

      {error && <p className="error">{error}</p>}

      {loading ? <SkeletonTable rows={6} columns={4} /> : rows.length === 0 ? (
        <div className="card">
          <EmptyState
            icon="contact"
            title={`No ${plural.toLowerCase()} yet`}
            line={isCustomer ? 'Add the people and companies you bill. Their balance and statement live here.' : 'Add the suppliers who send you bills, so you always know what you owe.'}
            action={canEdit ? { label: `Add a ${lower}`, onClick: () => setForm(blank) } : undefined}
          />
        </div>
      ) : (
        <div className="card table-wrap">
          <table>
            <thead>
              <tr>
                <SortTh sortKey="name" sort={partySort} onSort={togglePartySort}>Name</SortTh>
                <SortTh sortKey="email" sort={partySort} onSort={togglePartySort}>Email</SortTh>
                <SortTh sortKey="phone" sort={partySort} onSort={togglePartySort}>Phone</SortTh>
                {isCustomer && <SortTh sortKey="credit_limit" sort={partySort} onSort={togglePartySort} numeric>Credit limit</SortTh>}
                <ListFieldHeads list={listFields} />
                <SortTh sortKey="balance" sort={partySort} onSort={togglePartySort} numeric>{balanceLabel}</SortTh>
              </tr>
            </thead>
            <tbody>
              {rowsSorted.map((row) => (
                <tr key={row.id} {...rowOpener(() => setOpenId(row.id))}>
                  <td className="wrap">
                    <span className={styles.avatarRow}>
                      <Avatar name={row.name} />
                      <span>
                        <button type="button" className={`${styles.rowTitle} always`} onClick={() => setOpenId(row.id)}>{row.name}</button>
                        {!row.is_active && <> <StatusPill status="inactive" /></>}
                        <OriginBadge origin={origins[row.id]} />
                        {isCustomer && overLimit(row) && <> <span className="badge overdue">Over limit</span></>}
                      </span>
                    </span>
                  </td>
                  <td>{row.email || <span className="muted">None</span>}</td>
                  <td>{row.phone || <span className="muted">None</span>}</td>
                  {isCustomer && <td className="num">{row.credit_limit != null ? <Amount value={row.credit_limit} /> : <span className="muted">No limit</span>}</td>}
                  <ListFieldCells list={listFields} id={row.id} />
                  <td className="num"><Amount value={row.balance} dim={settled(row.balance)} /></td>
                </tr>
              ))}
              <tr className={styles.totalRow}>
                <td colSpan={(isCustomer ? 4 : 3) + listFields.fields.length}>Total</td>
                <td className="num"><Amount value={total} strong /></td>
              </tr>
            </tbody>
          </table>
        </div>
      )}

      <Drawer
        open={Boolean(open)}
        title={open?.name}
        subtitle={open ? (open.is_active ? singular : `Inactive ${lower}`) : undefined}
        onClose={() => setOpenId('')}
        footer={open && (
          <>
            {statementPath && <Link className="button" href={`${statementPath}?customer=${open.id}`}>Statement</Link>}
            {canEdit && <button disabled={busy} onClick={() => setActive(open, !open.is_active)}>{open.is_active ? 'Deactivate' : 'Reactivate'}</button>}
            {canEdit && <button className="primary" onClick={() => { setOpenId(''); edit(open); }}>Edit {lower}</button>}
          </>
        )}
      >
        {open && (
          <>
            <DrawerHero
              label={balanceLabel}
              value={<Amount value={open.balance} />}
              line={settled(open.balance) ? 'All settled.' : isCustomer ? 'Still to come in from open invoices.' : 'Still to pay on open bills.'}
              pill={!open.is_active ? <StatusPill status="inactive" /> : isCustomer && overLimit(open) ? <span className="badge overdue">Over limit</span> : undefined}
            />
            <Facts items={[
              ...(isCustomer ? [['Credit limit', open.credit_limit != null
                ? <span><Amount value={open.credit_limit} />{overLimit(open) ? <span className="muted"> · over by <Amount value={Number(open.balance) - Number(open.credit_limit)} /></span> : null}</span>
                : <span className="muted">No limit</span>] as [string, React.JSX.Element]] : []),
              ['Email', open.email ? <a href={`mailto:${open.email}`}>{open.email}</a> : <span className="muted">Not saved</span>],
              ['Phone', open.phone || <span className="muted">Not saved</span>],
              ['Tax number', open.tax_number || <span className="muted">Not saved</span>],
              ['Address', open.address ? <span style={{ whiteSpace: 'pre-wrap' }}>{open.address}</span> : <span className="muted">Not saved</span>]
            ]} />
            {statementPath && <p className="muted">Every invoice and payment for {open.name} is on their statement.</p>}
            <Attachments recordType={isCustomer ? 'customer' : 'vendor'} recordId={open.id} />
          </>
        )}
      </Drawer>

      {form && <PartyForm initial={form} noun={noun} label={lower} path={path} onClose={() => setForm(null)} onSaved={load} />}
    </div>
  );
}

function PartyForm({ initial, noun, label, path, onClose, onSaved }: { initial: any; noun: string; label: string; path: string; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState<any>(initial);
  const [error, setError] = useState('');
  const set = (field: string, value: string) => setForm({ ...form, [field]: value });

  const custom = useRecordFields(noun === 'customer' ? 'customer' : 'vendor', initial.id);

  const { busy, run } = useSubmit();
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      const { name, email, phone, address, tax_number, credit_limit } = form;
      const body = { name, email, phone, address, tax_number };
      try {
        const id = form.id ? (await api.put(`${path}/${form.id}`, body), form.id) : (await api.post(path, body))?.id;
        const limitChanged = String(credit_limit ?? '') !== String(initial.credit_limit ?? '');
        if (noun === 'customer' && id && limitChanged) await saveCreditLimit(id, credit_limit);
        await custom.save(id).catch((err: any) => toast.error('Custom fields not saved', { detail: err.message }));
        toast.success(form.id ? 'Changes saved' : `${name} added`, { detail: form.id ? `${name} is up to date.` : `You can now pick them on ${noun === 'customer' ? 'invoices' : 'bills'}.` });
        await onSaved();
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={form.id ? `Edit ${label}` : `New ${label}`} onClose={onClose}>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Name<input required value={form.name} onChange={(e) => set('name', e.target.value)} /></label>
          <label>Email<input type="email" value={form.email} onChange={(e) => set('email', e.target.value)} /></label>
          <label>Phone<input value={form.phone} onChange={(e) => set('phone', e.target.value)} /></label>
          <label>Tax number (TRN / VAT)<input value={form.tax_number || ''} placeholder="e.g. 100123456700003" onChange={(e) => set('tax_number', e.target.value)} /></label>
          {noun === 'customer' && (
            <label>Credit limit<input inputMode="decimal" value={form.credit_limit ?? ''} placeholder="Blank for no limit" onChange={(e) => set('credit_limit', e.target.value)} /></label>
          )}
        </div>
        <label style={{ marginTop: 12 }}>Address<textarea rows={2} value={form.address} onChange={(e) => set('address', e.target.value)} /></label>
        <RecordFieldInputs custom={custom} />
        {error && <p className="error">{error}</p>}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
