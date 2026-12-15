import { FormEvent, useEffect, useState } from 'react';
import AccountingNav from '@/components/AccountingNav';
import { PageHead } from '@/components/AccountingKit';
import AppShell, { useAccount } from '@/components/AppShell';
import ErrorNotice from '@/components/ErrorNotice';
import EmptyState from '@/components/EmptyState';
import Modal from '@/components/Modal';
import { SkeletonTable } from '@/components/Skeleton';
import { toast } from '@/components/Toast';
import { confirmDialog } from '@/components/ConfirmDialog';
import { money } from '@/lib/api';
import { rpc } from '@/lib/db';
import useSubmit from '@/lib/useSubmit';

export default function TargetCosting() {
  return <AppShell><TargetApp /></AppShell>;
}

type Part = { name: string; amount: number };
type Target = { id: string; name: string; item_id: string | null; item_name: string | null; sku: string | null;
  target_price: number; target_margin_pct: number; components: Part[]; note: string | null; allowed_cost: number;
  current_cost: number | null; cost_source: string | null; gap: number | null; current_margin_pct: number | null; status: string; why: string };
type Item = { id: string; name: string; sku: string | null; avg_cost: number; price: number };
type Data = { currency: string; targets: Target[]; items: Item[] };

const TONE: Record<string, string> = { meets: 'good', close: 'warn', over: 'danger', 'no cost yet': '' };
const LABEL: Record<string, string> = { meets: 'Meets target', close: 'Close', over: 'Over target', 'no cost yet': 'No cost yet' };

function TargetApp() {
  const [data, setData] = useState<Data | null>(null);
  const [error, setError] = useState('');
  const [editing, setEditing] = useState<Target | 'new' | null>(null);
  const [open, setOpen] = useState<string | null>(null);
  const canEdit = useAccount()?.canEdit;
  const { busy, run } = useSubmit();

  const load = async () => {
    try {
      setData(await rpc<Data>('accounting', 'target_costing'));
      setError('');
    } catch (err: any) {
      setError(err.message);
    }
  };
  useEffect(() => { load(); }, []);

  const remove = (t: Target) => run(async () => {
    if (!(await confirmDialog(`Delete the target for ${t.name}? This can’t be undone.`))) return;
    try {
      await rpc('accounting', 'target_cost_delete', { p_id: t.id });
      await load();
      toast.success('Target deleted', { detail: t.name });
    } catch (err: any) {
      setError(err.message);
    }
  });

  const cur = data?.currency;
  const over = data?.targets.filter((t) => t.status === 'over').length || 0;

  return (
    <div className="stack">
      <AccountingNav />
      <PageHead title="Target costing"
        line="Start from the price customers will pay and the margin you want, and see the most a product can cost. Then compare with what it costs today.">
        {canEdit && <button className="primary" onClick={() => setEditing('new')}>New target</button>}
      </PageHead>

      {error && <ErrorNotice message={error} onRetry={load} />}

      {!data ? <SkeletonTable rows={4} columns={6} /> : data.targets.length === 0 ? (
        <div className="card">
          <EmptyState icon="inbox" title="No targets yet" line="Add a product with the price you want to sell at and the margin you need."
            action={canEdit ? { label: 'New target', onClick: () => setEditing('new') } : undefined} />
        </div>
      ) : (
        <>
          {over > 0 && <div className="card"><p><strong>{over}</strong> product{over === 1 ? ' costs' : 's cost'} more than the target allows.</p></div>}
          <div className="card table-wrap" aria-live="polite">
            <table>
              <thead>
                <tr><th>Product</th><th className="num">Target price</th><th className="num">Wanted margin</th><th className="num">Most it can cost</th>
                  <th className="num">Costs today</th><th className="num">Gap</th><th>Status</th><th /></tr>
              </thead>
              <tbody>
                {data.targets.map((t) => [
                  <tr key={t.id}>
                    <td className="wrap"><strong>{t.name}</strong>{t.item_name && <div className="muted">{t.sku ? `${t.sku} ` : ''}{t.item_name}</div>}</td>
                    <td className="num">{money(t.target_price, cur)}</td>
                    <td className="num">{t.target_margin_pct}%</td>
                    <td className="num">{money(t.allowed_cost, cur)}</td>
                    <td className="num">{t.current_cost === null ? '-' : money(t.current_cost, cur)}</td>
                    <td className={`num ${(t.gap || 0) > 0 ? 'negative' : ''}`}>{t.gap === null ? '-' : money(t.gap, cur)}</td>
                    <td><span className={`badge ${TONE[t.status] || ''}`}>{LABEL[t.status] || t.status}</span></td>
                    <td>
                      <div className="row-actions">
                        <button className="small" aria-expanded={open === t.id} onClick={() => setOpen(open === t.id ? null : t.id)}>Why?</button>
                        {canEdit && <button className="small" disabled={busy} onClick={() => setEditing(t)}>Edit</button>}
                        {canEdit && <button className="small" disabled={busy} onClick={() => remove(t)}>Delete</button>}
                      </div>
                    </td>
                  </tr>,
                  open === t.id && <tr key={`${t.id}-why`}><td colSpan={8} className="wrap muted">{t.why}</td></tr>
                ])}
              </tbody>
            </table>
          </div>
        </>
      )}

      {editing && data && (
        <TargetForm target={editing === 'new' ? null : editing} items={data.items} currency={cur}
          onClose={() => setEditing(null)} onSaved={load} />
      )}
    </div>
  );
}

type PartRow = { name: string; amount: string };

function TargetForm({ target, items, currency, onClose, onSaved }: {
  target: Target | null; items: Item[]; currency?: string; onClose: () => void; onSaved: () => Promise<void> }) {
  const [name, setName] = useState(target?.name || '');
  const [itemId, setItemId] = useState(target?.item_id || '');
  const [price, setPrice] = useState(target ? String(target.target_price) : '');
  const [margin, setMargin] = useState(target ? String(target.target_margin_pct) : '30');
  const [parts, setParts] = useState<PartRow[]>(target?.components.map((p) => ({ name: p.name, amount: String(p.amount) })) || []);
  const [note, setNote] = useState(target?.note || '');
  const [error, setError] = useState('');
  const { busy, run } = useSubmit();

  const priceN = Number(price) || 0;
  const marginN = Number(margin) || 0;
  const allowed = priceN * (1 - marginN / 100);
  const partsTotal = parts.reduce((sum, p) => sum + (Number(p.amount) || 0), 0);
  const item = items.find((i) => i.id === itemId);

  const pickItem = (id: string) => {
    setItemId(id);
    const found = items.find((i) => i.id === id);
    if (found && !name) setName(found.name);
    if (found && !price && found.price > 0) setPrice(String(found.price));
  };
  const setPart = (index: number, patch: Partial<PartRow>) => setParts(parts.map((p, i) => (i === index ? { ...p, ...patch } : p)));

  const submit = (event: FormEvent) => {
    event.preventDefault();
    return run(async () => {
      try {
        const components = parts.filter((p) => p.name.trim() || p.amount.trim()).map((p) => ({ name: p.name.trim(), amount: Number(p.amount) }));
        await rpc('accounting', 'target_cost_save', {
          p_id: target?.id || null, p_name: name, p_item: itemId || null, p_target_price: priceN,
          p_target_margin_pct: marginN, p_components: components, p_note: note
        });
        await onSaved();
        toast.success(target ? 'Target updated' : 'Target added', { detail: name });
        onClose();
      } catch (err: any) {
        setError(err.message);
      }
    });
  };

  return (
    <Modal title={target ? 'Edit target' : 'New target'} onClose={onClose} wide>
      <form onSubmit={submit}>
        <div className="form-grid">
          <label>Stock item (optional)
            <select value={itemId} onChange={(e) => pickItem(e.target.value)}>
              <option value="">Not linked</option>
              {items.map((i) => <option key={i.id} value={i.id}>{i.sku ? `${i.sku} ` : ''}{i.name}</option>)}
            </select>
          </label>
          <label>Product name<input required maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
          <label>Price customers will pay<input required type="number" min="0.01" step="0.01" value={price} onChange={(e) => setPrice(e.target.value)} /></label>
          <label>Margin you want (%)<input required type="number" min="0" max="99.99" step="0.01" value={margin} onChange={(e) => setMargin(e.target.value)} /></label>
        </div>

        <h3>What it costs to make or buy</h3>
        <p className="muted">
          List the parts of the cost (materials, labour, packaging). Leave this empty to use the stock item&apos;s average cost
          {item ? ` (${money(item.avg_cost, currency)})` : ''}.
        </p>
        {parts.map((p, i) => (
          <div className="form-grid" key={i}>
            <label>Part<input maxLength={120} value={p.name} onChange={(e) => setPart(i, { name: e.target.value })} /></label>
            <label>Cost<input type="number" min="0" step="0.01" value={p.amount} onChange={(e) => setPart(i, { amount: e.target.value })} /></label>
            <div><button type="button" className="small" onClick={() => setParts(parts.filter((_, j) => j !== i))}>Remove</button></div>
          </div>
        ))}
        {parts.length < 50 && <button type="button" className="small" onClick={() => setParts([...parts, { name: '', amount: '' }])}>Add a part</button>}

        <label>Note<textarea maxLength={1000} value={note} onChange={(e) => setNote(e.target.value)} /></label>

        {priceN > 0 && (
          <p>
            The most it can cost is <strong>{money(allowed, currency)}</strong>.
            {parts.length > 0 && <> The parts add up to <strong>{money(partsTotal, currency)}</strong>
              {partsTotal > allowed ? `, ${money(partsTotal - allowed, currency)} too much.` : ', within target.'}</>}
          </p>
        )}
        {error && <ErrorNotice message={error} />}
        <div className="form-actions">
          <button disabled={busy} className="primary">Save</button>
          <button type="button" onClick={onClose}>Cancel</button>
        </div>
      </form>
    </Modal>
  );
}
