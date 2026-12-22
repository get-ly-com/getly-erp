import { useCallback, useEffect, useState } from 'react';
import { confirmDialog } from '@/components/ConfirmDialog';
import ErrorNotice from '@/components/ErrorNotice';
import { toast } from '@/components/Toast';
import { SetupOffer, companiesApi, countsText } from '@/lib/platformCompanies';
import useSubmit from '@/lib/useSubmit';

// ErpJoy offers a ready setup. The owner decides; only what is missing is ever added. Shows nothing when there is no offer.
export default function SetupOffersCard() {
  const [offers, setOffers] = useState<SetupOffer[]>([]);
  const [error, setError] = useState('');
  const load = useCallback(() => companiesApi.offers().then((r) => { setOffers(r || []); setError(''); }).catch((err) => setError(err.message)), []);
  useEffect(() => { load(); }, [load]);
  const { busy, run } = useSubmit();

  const decide = (offer: SetupOffer, accept: boolean) => run(async () => {
    if (accept && !(await confirmDialog(`Add this setup to your company? It includes ${countsText(offer.parts)}. Anything you already have stays as it is.`, { confirmLabel: 'Add it' }))) return;
    try {
      const r = await companiesApi.decide(offer.id, accept);
      toast.success(accept ? `Added: ${countsText(r.copied || {})}` : 'Refused. Nothing was added.');
    } catch (err: any) { toast.error(err.message); }
    await load();
  });

  if (error) return <ErrorNotice title="Setup offers didn’t load" message={error} onRetry={load} />;
  return (
    <>
      {offers.map((offer) => (
        <section key={offer.id} className="card stack" aria-label="A setup offered by ErpJoy">
          <h2 style={{ margin: 0 }}>ErpJoy offers to add a ready setup</h2>
          <p style={{ margin: 0 }}>It includes {countsText(offer.parts)}. Only what you don’t have is added, and nothing you have is changed.</p>
          {offer.note && <p className="muted" style={{ margin: 0 }}>Their note: “{offer.note}”</p>}
          <div style={{ display: 'flex', gap: 8 }}>
            <button type="button" className="primary" disabled={busy} onClick={() => decide(offer, true)}>Add it</button>
            <button type="button" className="ghost" disabled={busy} onClick={() => decide(offer, false)}>No thanks</button>
          </div>
        </section>
      ))}
    </>
  );
}
