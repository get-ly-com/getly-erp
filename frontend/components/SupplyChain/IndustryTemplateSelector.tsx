const trades = ['Pharma', 'Luxury', 'Food', 'Electronics', 'Fashion', 'Automotive', 'Chemicals', 'Textiles'];
export default function IndustryTemplateSelector({selected, onChange}: any) {
  return <div><label style={{fontSize:'0.875rem', fontWeight:'600', display:'block', marginBottom:'0.5rem'}}>Select Industry/Trade (1,350 available)</label><select value={selected} onChange={e=>onChange(e.target.value)} style={{width:'100%', padding:'0.75rem', border:'1px solid #d1d5db', borderRadius:'0.375rem'}}><optgroup label="Featured">{trades.map(t=><option key={t} value={t}>{t}</option>)}</optgroup><option value="">View all 1,350 trades...</option></select></div>;
}
