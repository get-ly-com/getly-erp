export default function DemandForecast({forecast}: any) {
  return <div style={{display:'grid', gridTemplateColumns:'repeat(12, 1fr)', gap:'0.5rem'}}>{forecast.map((f:any, i:number)=><div key={i} style={{textAlign:'center', padding:'0.75rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.375rem'}}><div style={{fontSize:'0.75rem', color:'#6b7280'}}>{f.month}</div><div style={{fontSize:'1.25rem', fontWeight:'bold', marginTop:'0.25rem'}}>{f.demand}K</div></div>)}</div>;
}
