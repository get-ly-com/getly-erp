export default function SupplierRankings({rankings}: any) {
  return <div>{rankings.map((r:any)=><div key={r.id} style={{padding:'1rem', border:'1px solid #e5e7eb', marginBottom:'0.5rem', borderRadius:'0.375rem'}}><div style={{fontWeight:'600'}}>{r.supplier}</div><div style={{fontSize:'0.875rem', color:'#6b7280'}}>Score: {r.score}</div></div>)}</div>;
}
