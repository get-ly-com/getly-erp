import { useState } from 'react';
export default function GODModeOverride({auction, onOverride}: any) {
  const [showOverride, setShowOverride] = useState(false);
  return <>
    <button onClick={()=>setShowOverride(true)} style={{padding:'0.5rem 1rem', background:'#8b5cf6', color:'white', border:'none', borderRadius:'0.375rem', cursor:'pointer'}}>GOD-MODE Override</button>
    {showOverride && <div style={{position:'fixed', inset:'0', background:'rgba(0,0,0,0.5)', display:'flex', alignItems:'center', justifyContent:'center', zIndex:'50'}}><div style={{background:'white', padding:'2rem', borderRadius:'0.75rem', maxWidth:'400px'}}><h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>Override Supplier Selection</h2><div style={{marginBottom:'1rem', fontSize:'0.875rem'}}><p>Audit trail will record this override with reason</p><textarea placeholder="Override reason (required)" style={{width:'100%', padding:'0.75rem', border:'1px solid #d1d5db', borderRadius:'0.375rem', marginTop:'0.5rem', minHeight:'100px'}}/></div><div style={{display:'flex', gap:'1rem'}}><button onClick={()=>setShowOverride(false)} style={{flex:1, padding:'0.75rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer'}}>Cancel</button><button onClick={()=>{onOverride(); setShowOverride(false);}} style={{flex:1, padding:'0.75rem', background:'#8b5cf6', color:'white', border:'none', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>Confirm Override</button></div></div></div>}
  </>;
}
