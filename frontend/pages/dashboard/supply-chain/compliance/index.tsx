import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import PageHead from '@/components/PageHead';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';

const INDUSTRIES = [
  'Pharma', 'Luxury', 'Food', 'Electronics', 'Fashion', 'Automotive', 'Chemicals', 'Textiles'
];

export default function IndustryCompliance() {
  const { tenant } = useAccount();
  const [selectedTrade, setSelectedTrade] = useState('Pharma');
  const [template, setTemplate] = useState<any>(null);
  const [shipments, setShipments] = useState<any[]>([]);
  const [loading, setLoading] = useState(false);

  useEffect(() => {
    if (!tenant) return;
    setLoading(true);
    Promise.all([
      rpc('industry.get_supply_chain_template', { p_tenant: tenant, p_trade: selectedTrade }),
      rpc('industry.get_shipments_audit_trail', { p_tenant: tenant, p_trade: selectedTrade })
    ]).then(([t, s]) => {
      setTemplate(t || {});
      setShipments(s || []);
      setLoading(false);
    });
  }, [tenant, selectedTrade]);

  if (!tenant) return <AppShell loading/>;

  return <AppShell>
    <PageHead title="Industry Compliance" subtitle="Pre-built templates & traceability for 1,350 trades" />
    
    <div style={{display:'grid', gridTemplateColumns:'250px 1fr', gap:'2rem'}}>
      <div>
        <h3 style={{fontSize:'0.875rem', fontWeight:'600', color:'#6b7280', marginBottom:'0.75rem', textTransform:'uppercase'}}>Select Industry</h3>
        <div style={{display:'grid', gap:'0.5rem'}}>
          {INDUSTRIES.map(ind => <button key={ind} onClick={()=>setSelectedTrade(ind)} style={{textAlign:'left', padding:'0.75rem 1rem', background:selectedTrade===ind ? '#3b82f6' : '#f3f4f6', color:selectedTrade===ind ? 'white' : '#1f2937', border:'none', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>{ind}</button>)}
        </div>
      </div>

      <div>
        {loading ? <Skeleton/> : (
          <>
            <div style={{background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem', padding:'1.5rem', marginBottom:'2rem'}}>
              <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>✓ {selectedTrade} Compliance Checklist</h2>
              <div style={{display:'grid', gap:'0.75rem'}}>
                {(template.requirements || []).map((req: any, i: number) => <div key={i} style={{display:'flex', alignItems:'center', gap:'0.75rem', padding:'0.75rem', background:'#f9fafb', borderRadius:'0.5rem'}}>
                  <input type="checkbox" checked={req.completed} style={{cursor:'pointer', width:'18px', height:'18px'}}/>
                  <div>
                    <div style={{fontWeight:'600', fontSize:'0.875rem'}}>{req.name}</div>
                    <div style={{fontSize:'0.75rem', color:'#6b7280'}}>{req.description}</div>
                  </div>
                </div>)}
              </div>
            </div>

            <div>
              <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>🔗 Shipment Traceability ({shipments.length})</h2>
              <div style={{display:'grid', gap:'1rem'}}>
                {shipments.map((s: any, i: number) => <ShipmentCard key={i} shipment={s}/>)}
              </div>
            </div>
          </>
        )}
      </div>
    </div>
  </AppShell>;
}

function ShipmentCard({shipment}: any) {
  return <div style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem'}}>
    <div style={{display:'flex', justifyContent:'space-between', alignItems:'start', marginBottom:'0.75rem'}}>
      <div>
        <div style={{fontWeight:'600'}}>{shipment.shipment_id}</div>
        <div style={{fontSize:'0.875rem', color:'#6b7280'}}>{shipment.origin} → {shipment.destination}</div>
      </div>
      <span style={{background:'#dbeafe', color:'#1e40af', padding:'0.25rem 0.75rem', borderRadius:'0.25rem', fontSize:'0.75rem', fontWeight:'600'}}>{shipment.status}</span>
    </div>
    <div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.75rem'}}>
      <div>Items: {shipment.item_count}</div>
      <div>Docs: {shipment.docs_count} uploaded</div>
    </div>
    <div style={{display:'flex', gap:'0.5rem'}}>
      <button style={{flex:1, padding:'0.5rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer', fontSize:'0.875rem', fontWeight:'600'}}>View Docs</button>
      <button style={{flex:1, padding:'0.5rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer', fontSize:'0.875rem', fontWeight:'600'}}>Blockchain</button>
    </div>
  </div>;
}
