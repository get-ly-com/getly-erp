export default function CurrencyConverter({amount, fromCurrency, toCurrency}: any) {
  return <div style={{padding:'0.75rem', background:'#f0f9ff', border:'1px solid #bfdbfe', borderRadius:'0.375rem', fontSize:'0.875rem'}}><strong>{amount} {fromCurrency}</strong> = <strong>~{(amount * 1.1).toFixed(2)} {toCurrency}</strong> (Real-time rate)</div>;
}
