export default function MetricsWidget({metrics}: any) {
  return <div style={{display:'grid', gridTemplateColumns:'repeat(auto-fit, minmax(200px, 1fr))', gap:'1rem'}}>{Object.entries(metrics||{}).map(([k, v])=><div key={k} style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem'}}><div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.5rem', textTransform:'capitalize'}}>{k.replace(/_/g, ' ')}</div><div style={{fontSize:'1.5rem', fontWeight:'bold'}}>{v}</div></div>)}</div>;
}
