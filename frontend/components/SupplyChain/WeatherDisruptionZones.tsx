export default function WeatherDisruptionZones({zones}: any) {
  return <div style={{display:'grid', gap:'0.75rem'}}>{zones.map((z:any)=><div key={z.id} style={{padding:'1rem', background:'white', border:'2px solid #ef4444', borderRadius:'0.75rem'}}><div style={{fontWeight:'600', marginBottom:'0.5rem'}}>⚠️ {z.zone}</div><div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.5rem'}}>{z.description}</div><div style={{fontSize:'0.75rem', color:'#dc2626'}}>Impact: {z.affected_routes} routes</div></div>)}</div>;
}
