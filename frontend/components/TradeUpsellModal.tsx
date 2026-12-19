import { useEffect, useState } from 'react';
import { rpc } from '@/lib/db';
import { api } from '@/lib/api';
import Icon from '@/components/Icon';
import s from '@/styles/modal.module.css';

type SuggestedTrade = {
  code: string;
  name: string;
  path: string;
  pack: string | null;
  description: string;
};

export default function TradeUpsellModal({
  firstTrade,
  firstTradeName,
  onClose,
  onUpgrade,
  onAddTrade,
  plan,
  tradesUsed,
  tradesLimit,
}: {
  firstTrade: string;
  firstTradeName: string;
  onClose: () => void;
  onUpgrade: (plan: 'starter' | 'pro') => void;
  onAddTrade: (tradeCode: string) => Promise<void>;
  plan: 'free' | 'starter' | 'pro';
  tradesUsed: number;
  tradesLimit: number | null;
}) {
  const [suggested, setSuggested] = useState<SuggestedTrade[]>([]);
  const [loading, setLoading] = useState(true);
  const [busy, setBusy] = useState(false);
  const [selected, setSelected] = useState<string[]>([]);

  useEffect(() => {
    if (!firstTrade) return;
    let live = true;
    rpc<SuggestedTrade[]>('core', 'get_suggested_trades', { p_first_trade: firstTrade, p_limit: 5 })
      .then((trades) => {
        if (live) setSuggested(trades || []);
      })
      .catch(() => {
        if (live) setSuggested([]);
      })
      .finally(() => {
        if (live) setLoading(false);
      });
    return () => { live = false; };
  }, [firstTrade]);

  const canAddMore = tradesLimit === null || tradesUsed < tradesLimit;
  const maxAddable = tradesLimit ? tradesLimit - tradesUsed : suggested.length;
  const selectableTrades = suggested.slice(0, maxAddable);

  const handleAddTrade = async (tradeCode: string) => {
    setBusy(true);
    try {
      await onAddTrade(tradeCode);
      setSelected((s) => [...s, tradeCode]);
    } catch (err: any) {
      console.error('Failed to add trade:', err);
    }
    setBusy(false);
  };

  const handleUpgrade = (tier: 'starter' | 'pro') => {
    onUpgrade(tier);
  };

  if (loading) {
    return (
      <div className={s.modal} onClick={onClose}>
        <div className={s.dialog} onClick={(e) => e.stopPropagation()}>
          <div className={s.header}>
            <h2>Building your business toolkit…</h2>
            <button type="button" className={`${s.close} ghost`} onClick={onClose}>✕</button>
          </div>
          <div className={s.body} style={{ textAlign: 'center', padding: '40px 20px' }}>
            <div style={{ opacity: 0.6 }}>Loading suggestions…</div>
          </div>
        </div>
      </div>
    );
  }

  return (
    <div className={s.modal} onClick={onClose}>
      <div className={s.dialog} onClick={(e) => e.stopPropagation()} style={{ maxWidth: 500 }}>
        <div className={s.header}>
          <h2>Unlock more with additional trades</h2>
          <button type="button" className={`${s.close} ghost`} onClick={onClose}>✕</button>
        </div>

        <div className={s.body} style={{ gap: 20 }}>
          <div style={{ padding: '12px 16px', backgroundColor: 'var(--bg2)', borderRadius: 8 }}>
            <p style={{ margin: 0, fontSize: 13 }}>
              <strong>{firstTradeName}</strong> is your foundation. Businesses often operate across multiple trade codes.
            </p>
          </div>

          {suggested.length > 0 && canAddMore && (
            <>
              <div>
                <h3 style={{ marginBottom: 12, fontSize: 14 }}>Related businesses you might run:</h3>
                <div style={{ display: 'grid', gap: 8 }}>
                  {selectableTrades.map((trade) => (
                    <button
                      key={trade.code}
                      type="button"
                      disabled={busy || selected.includes(trade.code)}
                      className="ghost"
                      onClick={() => handleAddTrade(trade.code)}
                      style={{
                        padding: '12px 14px',
                        textAlign: 'left',
                        borderRadius: 6,
                        border: '1px solid var(--b3)',
                        backgroundColor: selected.includes(trade.code) ? 'var(--bg2)' : 'transparent',
                        cursor: selected.includes(trade.code) ? 'default' : 'pointer',
                        opacity: selected.includes(trade.code) ? 0.6 : 1,
                        display: 'flex',
                        gap: 10,
                        alignItems: 'flex-start',
                      }}
                    >
                      <span style={{ marginTop: 2 }}>
                        {selected.includes(trade.code) ? '✓' : '+'}
                      </span>
                      <span style={{ flex: 1 }}>
                        <strong style={{ display: 'block' }}>{trade.name}</strong>
                        <small style={{ color: 'var(--text3)', display: 'block', marginTop: 2 }}>
                          {trade.path}
                        </small>
                      </span>
                    </button>
                  ))}
                </div>
              </div>

              {plan === 'free' && (
                <div style={{ padding: '12px 16px', backgroundColor: 'var(--bg2)', borderRadius: 8 }}>
                  <p style={{ margin: '0 0 10px', fontSize: 13 }}>
                    <strong>Free plan:</strong> Limited to 1 trade. Need more?
                  </p>
                  <div style={{ display: 'grid', gap: 8 }}>
                    <button
                      type="button"
                      className="primary"
                      onClick={() => handleUpgrade('starter')}
                      style={{ fontSize: 13, padding: '10px 12px' }}
                    >
                      Upgrade to Starter (5 trades)
                    </button>
                    <button
                      type="button"
                      className="ghost"
                      onClick={() => handleUpgrade('pro')}
                      style={{ fontSize: 13, padding: '10px 12px' }}
                    >
                      Upgrade to Pro (unlimited)
                    </button>
                  </div>
                </div>
              )}

              {plan === 'starter' && tradesUsed >= tradesLimit && (
                <div style={{ padding: '12px 16px', backgroundColor: 'var(--bg2)', borderRadius: 8 }}>
                  <p style={{ margin: '0 0 10px', fontSize: 13 }}>
                    <strong>Starter plan:</strong> {tradesUsed} of {tradesLimit} trades used. Need unlimited?
                  </p>
                  <button
                    type="button"
                    className="primary"
                    onClick={() => handleUpgrade('pro')}
                    style={{ fontSize: 13, padding: '10px 12px', width: '100%' }}
                  >
                    Upgrade to Pro (unlimited)
                  </button>
                </div>
              )}
            </>
          )}

          {!suggested.length && (
            <p className="muted" style={{ fontSize: 13, textAlign: 'center', padding: '20px 0' }}>
              No complementary businesses found, but you can add more trades later in Settings.
            </p>
          )}
        </div>

        <div className={s.footer}>
          <button type="button" className="ghost" onClick={onClose}>
            Skip for now
          </button>
          {selected.length > 0 && (
            <button
              type="button"
              className="primary"
              disabled={busy}
              onClick={() => {
                onClose();
              }}
            >
              Continue ({selected.length} added)
            </button>
          )}
        </div>
      </div>
    </div>
  );
}
