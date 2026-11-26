import { useState } from 'react';
export default function AutoRerouteToggle({onToggle}: any) {
  const [enabled, setEnabled] = useState(false);
  return <div style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem', display:'flex', alignItems:'center', justifyContent:'space-between'}}><div><div style={{fontWeight:'600', marginBottom:'0.25rem'}}>Auto-Rerouting</div><div style={{fontSize:'0.875rem', color:'#6b7280'}}>Automatically reroute orders when disruptions detected</div></div><button onClick={()=>{setEnabled(!enabled); onToggle(!enabled);}} style={{padding:'0.5rem 1.5rem', background:enabled ? '#10b981' : '#d1d5db', color:enabled ? 'white' : '#1f2937', border:'none', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>{enabled ? 'ON' : 'OFF'}</button></div>;
}
