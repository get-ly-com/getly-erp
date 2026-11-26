export default function PaymentTermsOptimizer({cashflow}: any) {
  const terms = [{days: 30, rate: 1.0}, {days: 60, rate: 0.5}, {days: 90, rate: 0}];
  return <div style={{display:'grid', gap:'1rem'}}>{terms.map(t=><button key={t.days} style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem', textAlign:'left', cursor:'pointer'}}><div style={{fontWeight:'600'}}>{t.days}-Day Terms</div><div style={{fontSize:'0.875rem', color:'#6b7280', marginTop:'0.25rem'}}>Early-pay discount: {t.rate}%</div></button>)}</div>;
}
