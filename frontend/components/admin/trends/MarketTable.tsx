import { CHOICE, type Market, PART, SIGNAL, change, partText, topReasons } from '@/lib/platformTrends';

export default function MarketTable({ markets, onOpen }: { markets: Market[]; onOpen: (country: string) => void }) {
  return (
    <div className="table-wrap">
      <table className="table">
        <thead><tr><th scope="col">Country</th><th scope="col">Signal</th><th scope="col">Score</th><th scope="col">In a month</th><th scope="col">Main reasons</th><th scope="col">Your decision</th></tr></thead>
        <tbody>
          {markets.map((m) => (
            <tr key={m.country}>
              <td><button type="button" className="link" onClick={() => onOpen(m.country)} aria-label={`Open ${m.name}`} style={{ fontWeight: 600 }}>{m.name}</button></td>
              <td><span className={`badge ${SIGNAL[m.signal].badge}`}>{SIGNAL[m.signal].text}</span></td>
              <td style={{ fontVariantNumeric: 'tabular-nums' }}>{m.score ?? '—'}</td>
              <td>{change(m)}</td>
              <td style={{ whiteSpace: 'normal', minWidth: 260 }}>
                {topReasons(m).map((k) => <span key={k} className="small" style={{ display: 'block' }}><strong>{PART[k]}:</strong> {partText(m, k)}</span>)}
                {!topReasons(m).length && <span className="muted small">Nothing stands out</span>}
              </td>
              <td>{m.choice ? CHOICE[m.choice] : <span className="muted">None yet</span>}</td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
}
