import { FormEvent, useCallback, useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import EmptyState from '@/components/EmptyState';
import ErrorNotice from '@/components/ErrorNotice';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { formatDate, money, today } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

type Tariff = { id: string; hs_code: string; import_country: string; description: string | null; duty_rate: number; vat_rate: number;
  duty_free_upto: number; pref_rate: number | null; pref_origins: string[] };
type Entry = { id: string; reference: string | null; entry_date: string; hs_code: string; origin_country: string; import_country: string;
  goods_value: number; freight: number; insurance: number; customs_value: number; duty_rate_used: number; duty: number; import_vat: number; why: string };
type Overview = { tariffs: Tariff[]; entries: Entry[]; totals: { entries: number; duty: number; import_vat: number } };
type Estimate = { found: boolean; why: string; customs_value?: number; duty_rate?: number; duty?: number; import_vat?: number; landed_tax?: number };

const blankTariff = { hs_code: '', import_country: '', description: '', duty_rate: '0', vat_rate: '0', duty_free_upto: '0', pref_rate: '', pref_origins: '' };
const blankEntry = { reference: '', date: today(), hs: '', origin: '', import: '', goods: '', freight: '0', insurance: '0' };

export default function CustomsDuties() {
  return <AppShell><Customs /></AppShell>;
}

function Customs() {
  const [data, setData] = useState<Overview | null>(null);
  const [error, setError] = useState('');
  const [tariffForm, setTariffForm] = useState<typeof blankTariff | null>(null);
  const canEdit = useAccount()?.canEdit;

  const load = useCallback(async () => {
    try {
      setData(await rpc<Overview>('accounting', 'customs_overview'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  }, []);
  useEffect(() => { load(); }, [load]);

  const removeTariff = async (t: Tariff) => {
    if (!(await confirmDialog(`Delete the tariff for ${t.hs_code} into ${t.import_country}? Saved entries keep their amounts.`))) return;
    try {
      await rpc('accounting', 'customs_delete_tariff', { p_tariff: t.id });
      load();
    } catch (err: any) {
      toast.error(err.message);
    }
  };

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Customs duties" line="Work out import duty and import VAT before goods arrive. Keep your own tariff list by goods code and country; every answer shows how it was worked out.">
        {canEdit && <button onClick={() => setTariffForm({ ...blankTariff })}>Add tariff</button>}
      </PageHead>
      <ErrorNotice message={error} onRetry={load} />
      {!data && !error && <SkeletonTable />}
      {tariffForm && <TariffForm value={tariffForm} onClose={() => setTariffForm(null)} onSaved={() => { setTariffForm(null); load(); }} />}

      {data && data.tariffs.length === 0 && (
        <EmptyState icon="box" title="No tariffs yet" line="Add the goods codes you import, with the duty and import VAT for each country. Check rates with your customs broker."
          action={canEdit ? { label: 'Add tariff', onClick: () => setTariffForm({ ...blankTariff }) } : undefined} />
      )}

      {data && data.tariffs.length > 0 && <EntryForm canSave={!!canEdit} onSaved={load} />}

      {data && data.tariffs.length > 0 && (
        <div className="card table-wrap">
          <h2>Your tariff list</h2>
          <table>
            <thead><tr><th>Goods code</th><th>Into</th><th>Goods</th><th className="num">Duty</th><th className="num">Import VAT</th>
              <th className="num">Duty-free up to</th><th>Trade-deal rate</th><th /></tr></thead>
            <tbody>
              {data.tariffs.map((t) => (
                <tr key={t.id}>
                  <td>{t.hs_code}</td>
                  <td>{t.import_country}</td>
                  <td className="wrap">{t.description ?? ''}</td>
                  <td className="num">{Number(t.duty_rate)}%</td>
                  <td className="num">{Number(t.vat_rate)}%</td>
                  <td className="num">{money(t.duty_free_upto)}</td>
                  <td>{t.pref_rate !== null ? `${Number(t.pref_rate)}% from ${t.pref_origins.join(', ') || 'no countries'}` : '-'}</td>
                  <td>{canEdit && <>
                    <button type="button" className="small ghost" onClick={() => setTariffForm({
                      hs_code: t.hs_code, import_country: t.import_country, description: t.description ?? '', duty_rate: String(t.duty_rate),
                      vat_rate: String(t.vat_rate), duty_free_upto: String(t.duty_free_upto), pref_rate: t.pref_rate === null ? '' : String(t.pref_rate),
                      pref_origins: t.pref_origins.join(', ') })}>Edit</button>{' '}
                    <button type="button" className="small ghost" onClick={() => removeTariff(t)}>Delete</button>
                  </>}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}

      {data && data.entries.length > 0 && (
        <div className="card table-wrap">
          <h2>Import entries</h2>
          <p className="muted">This year: {data.totals.entries} entries, {money(data.totals.duty)} duty, {money(data.totals.import_vat)} import VAT.</p>
          <table>
            <thead><tr><th>Date</th><th>Reference</th><th>Goods code</th><th>From → into</th><th className="num">Customs value</th>
              <th className="num">Duty</th><th className="num">Import VAT</th><th>Why?</th></tr></thead>
            <tbody>
              {data.entries.map((e) => (
                <tr key={e.id}>
                  <td>{formatDate(e.entry_date)}</td>
                  <td>{e.reference ?? '-'}</td>
                  <td>{e.hs_code}</td>
                  <td>{e.origin_country} → {e.import_country}</td>
                  <td className="num">{money(e.customs_value)}</td>
                  <td className="num">{money(e.duty)}</td>
                  <td className="num">{money(e.import_vat)}</td>
                  <td className="wrap muted">{e.why}</td>
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      )}
    </div>
  );
}

function EntryForm({ canSave, onSaved }: { canSave: boolean; onSaved: () => void }) {
  const [f, setF] = useState(blankEntry);
  const [estimate, setEstimate] = useState<Estimate | null>(null);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const args = () => ({ p_hs: f.hs.replace(/\D/g, ''), p_origin: f.origin, p_import: f.import, p_goods: Number(f.goods),
    p_freight: Number(f.freight || 0), p_insurance: Number(f.insurance || 0) });

  const work = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        setEstimate(await rpc<Estimate>('accounting', 'customs_estimate', args()));
        setError('');
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  const save = () => run(async () => {
    try {
      await rpc('accounting', 'customs_save_entry', { ...args(), p_reference: f.reference, p_date: f.date });
      toast.success('Import entry saved');
      setF({ ...blankEntry, date: today() });
      setEstimate(null);
      onSaved();
    } catch (err: any) {
      setError(err.message);
    }
  });

  const set = (k: keyof typeof blankEntry, v: string) => { setF({ ...f, [k]: v }); setEstimate(null); };

  return (
    <form className="card" onSubmit={work}>
      <h2>Work out duty</h2>
      <div className="form-grid">
        <label>Goods code<input required inputMode="numeric" placeholder="847130" value={f.hs} onChange={(e) => set('hs', e.target.value)} /></label>
        <label>Made in (country code)<input required maxLength={2} placeholder="CN" value={f.origin} onChange={(e) => set('origin', e.target.value.toUpperCase())} /></label>
        <label>Imported into<input required maxLength={2} placeholder="GB" value={f.import} onChange={(e) => set('import', e.target.value.toUpperCase())} /></label>
        <label>Goods value<input type="number" step="any" min={0} required value={f.goods} onChange={(e) => set('goods', e.target.value)} /></label>
        <label>Freight<input type="number" step="any" min={0} value={f.freight} onChange={(e) => set('freight', e.target.value)} /></label>
        <label>Insurance<input type="number" step="any" min={0} value={f.insurance} onChange={(e) => set('insurance', e.target.value)} /></label>
        <label>Shipment reference<input maxLength={80} value={f.reference} onChange={(e) => set('reference', e.target.value)} /></label>
        <label>Date<input type="date" value={f.date} onChange={(e) => set('date', e.target.value)} /></label>
      </div>
      <ErrorNotice message={error} />
      {estimate && (
        <div className="card">
          {estimate.found ? (
            <p><strong>Duty {money(estimate.duty)}</strong>, import VAT {money(estimate.import_vat)}, total to pay at the border {money(estimate.landed_tax)}.</p>
          ) : <p><strong>No answer yet.</strong></p>}
          <p className="muted">Why? {estimate.why}</p>
        </div>
      )}
      <div className="form-actions">
        <button disabled={busy}>Work it out</button>
        {canSave && estimate?.found && <button type="button" className="primary" disabled={busy} onClick={save}>Save as import entry</button>}
      </div>
    </form>
  );
}

function TariffForm({ value, onClose, onSaved }: { value: typeof blankTariff; onClose: () => void; onSaved: () => void }) {
  const [f, setF] = useState(value);
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();
  const set = (k: keyof typeof blankTariff, v: string) => setF({ ...f, [k]: v });

  const save = (event: FormEvent) => {
    event.preventDefault();
    run(async () => {
      try {
        await rpc('accounting', 'customs_save_tariff', { p_tariff: { ...f,
          pref_origins: f.pref_origins.split(/[\s,]+/).map((c) => c.trim().toUpperCase()).filter(Boolean) } });
        toast.success('Tariff saved');
        onSaved();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <form className="card" onSubmit={save}>
      <h2>Tariff</h2>
      <div className="form-grid">
        <label>Goods code (4 to 10 digits)<input required pattern="[0-9]{4,10}" value={f.hs_code} onChange={(e) => set('hs_code', e.target.value)} /></label>
        <label>Imported into (country code)<input required maxLength={2} value={f.import_country} onChange={(e) => set('import_country', e.target.value.toUpperCase())} /></label>
        <label>Goods<input maxLength={200} value={f.description} onChange={(e) => set('description', e.target.value)} /></label>
        <label>Duty %<input type="number" step="any" min={0} required value={f.duty_rate} onChange={(e) => set('duty_rate', e.target.value)} /></label>
        <label>Import VAT %<input type="number" step="any" min={0} max={100} required value={f.vat_rate} onChange={(e) => set('vat_rate', e.target.value)} /></label>
        <label>No duty when value is up to<input type="number" step="any" min={0} value={f.duty_free_upto} onChange={(e) => set('duty_free_upto', e.target.value)} /></label>
        <label>Trade-deal duty %<input type="number" step="any" min={0} value={f.pref_rate} onChange={(e) => set('pref_rate', e.target.value)} /></label>
        <label>Trade-deal countries<input placeholder="TR, CH" value={f.pref_origins} onChange={(e) => set('pref_origins', e.target.value)} /></label>
      </div>
      <ErrorNotice message={error} />
      <div className="form-actions">
        <button type="button" onClick={onClose}>Cancel</button>
        <button className="primary" disabled={busy}>Save</button>
      </div>
    </form>
  );
}
