export default function GeopoliticalRiskMap({risks}: any) {
  return <div style={{display:'grid', gridTemplateColumns:'repeat(auto-fit, minmax(100px, 1fr))', gap:'0.75rem'}}>{risks.map((r:any)=><div key={r.country} style={{padding:'1rem', background:r.risk > 75 ? '#fee2e2' : r.risk > 50 ? '#fef3c7' : '#dbeafe', border:1px solid , borderRadius:'0.5rem', textAlign:'center'}}><div style={{fontWeight:'600', fontSize:'0.875rem'}}>{r.country}</div><div style={{fontSize:'1.75rem', fontWeight:'bold', marginTop:'0.25rem'}}>{r.risk}%</div></div>)}</div>;
}
