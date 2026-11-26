export default function RecallAutomation({onInitiate}: any) {
  return <button onClick={onInitiate} style={{width:'100%', padding:'1rem', background:'#ef4444', color:'white', border:'none', borderRadius:'0.75rem', cursor:'pointer', fontWeight:'bold', fontSize:'1rem'}}>⚠️ Initiate Product Recall (Instant broadcast to all suppliers)</button>;
}
