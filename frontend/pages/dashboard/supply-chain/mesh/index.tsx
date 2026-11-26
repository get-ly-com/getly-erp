import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import PageHead from '@/components/PageHead';
import Skeleton, { SkeletonTable } from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money, formatDate } from '@/lib/api';

export default function SupplyMesh() {
  const { tenant } = useAccount();
  const [auctions, setAuctions] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);
  const [selectedBids, setSelectedBids] = useState<any>(null);

  useEffect(() => {
    if (!tenant) return;
    rpc('supply_mesh.get_active_auctions', { p_tenant: tenant }).then(r => {
      setAuctions(r || []);
      setLoading(false);
    });
  }, [tenant]);

  if (loading) return <AppShell><SkeletonTable/></AppShell>;

  return <AppShell>
    <PageHead title="Supply Mesh" subtitle={${auctions.length} active auctions - Real-time supplier bids} />
    <div style={{overflowX:'auto'}}>
      <table style={{width:'100%', borderCollapse:'collapse'}}>
        <thead><tr style={{borderBottom:'2px solid #e5e7eb', background:'#f9fafb'}}>
          <th style={{padding:'1rem', textAlign:'left', fontWeight:'600'}}>PO #</th>
          <th style={{padding:'1rem', textAlign:'left', fontWeight:'600'}}>Item</th>
          <th style={{padding:'1rem', textAlign:'right', fontWeight:'600'}}>Qty</th>
          <th style={{padding:'1rem', textAlign:'left', fontWeight:'600'}}>AI Pick</th>
          <th style={{padding:'1rem', textAlign:'right', fontWeight:'600'}}>Price</th>
          <th style={{padding:'1rem', textAlign:'left', fontWeight:'600'}}>Delivery</th>
          <th style={{padding:'1rem', textAlign:'left', fontWeight:'600'}}>Risk Score</th>
          <th style={{padding:'1rem', textAlign:'center', fontWeight:'600'}}>Action</th>
        </tr></thead>
        <tbody>{auctions.map((a, i) => <tr key={i} style={{borderBottom:'1px solid #e5e7eb', background:i%2 ? '#fafafa' : 'white'}}>
          <td style={{padding:'1rem'}}>{a.po_number}</td>
          <td style={{padding:'1rem'}}>{a.item_description}</td>
          <td style={{padding:'1rem', textAlign:'right'}}>{a.quantity}</td>
          <td style={{padding:'1rem'}}><span style={{background:'#10b98130', color:'#047857', padding:'0.25rem 0.75rem', borderRadius:'0.25rem', fontSize:'0.875rem', fontWeight:'600'}}>{a.ai_pick_supplier}</span></td>
          <td style={{padding:'1rem', textAlign:'right', fontWeight:'600'}}>{money(a.best_price)}</td>
          <td style={{padding:'1rem'}}>{a.estimated_delivery}</td>
          <td style={{padding:'1rem'}}><ScoreBar score={a.risk_score}/></td>
          <td style={{padding:'1rem', textAlign:'center'}}><button onClick={()=>setSelectedBids(a)} style={{padding:'0.5rem 1rem', background:'#3b82f6', color:'white', border:'none', borderRadius:'0.375rem', cursor:'pointer'}}>View Bids</button></td>
        </tr>)}
        </tbody>
      </table>
    </div>
    {selectedBids && <BidsModal data={selectedBids} onClose={()=>setSelectedBids(null)} />}
  </AppShell>;
}

function ScoreBar({score}: any) {
  let color = '#10b981';
  if (score > 50) color = '#f59e0b';
  if (score > 75) color = '#ef4444';
  return <div style={{display:'flex', alignItems:'center', gap:'0.5rem'}}><div style={{width:'100%', height:'6px', background:'#e5e7eb', borderRadius:'3px', overflow:'hidden'}}><div style={{height:'100%', width:${Math.min(score, 100)}%, background:color}}/></div><span style={{fontSize:'0.75rem', fontWeight:'600'}}>{score}</span></div>;
}

function BidsModal({data, onClose}: any) {
  return <div style={{position:'fixed', inset:'0', background:'rgba(0,0,0,0.5)', display:'flex', alignItems:'center', justifyContent:'center', zIndex:'50'}}>
    <div style={{background:'white', borderRadius:'0.75rem', padding:'2rem', maxWidth:'600px', width:'90%', maxHeight:'80vh', overflow:'auto'}}>
      <h2 style={{fontSize:'1.5rem', fontWeight:'bold', marginBottom:'1rem'}}>Supplier Bids for {data.po_number}</h2>
      <div style={{display:'grid', gap:'1rem', marginBottom:'1rem'}}>
        {(data.bids || []).map((b: any, i: number) => <div key={i} style={{padding:'1rem', border:'1px solid #e5e7eb', borderRadius:'0.5rem'}}>
          <div style={{display:'grid', gridTemplateColumns:'1fr 1fr', gap:'1rem', marginBottom:'0.5rem'}}>
            <div><div style={{fontSize:'0.875rem', color:'#6b7280'}}>Supplier</div><div style={{fontWeight:'600'}}>{b.supplier_name}</div></div>
            <div><div style={{fontSize:'0.875rem', color:'#6b7280'}}>Price</div><div style={{fontWeight:'600', fontSize:'1.125rem', color:'#047857'}}>{money(b.price)}</div></div>
          </div>
          <div style={{display:'grid', gridTemplateColumns:'1fr 1fr 1fr', gap:'1rem', fontSize:'0.875rem', marginBottom:'1rem', paddingTop:'0.5rem', borderTop:'1px solid #e5e7eb'}}>
            <div><span style={{color:'#6b7280'}}>Delivery:</span> {b.delivery_days}d</div>
            <div><span style={{color:'#6b7280'}}>Risk:</span> {b.risk_score}%</div>
            <div><span style={{color:'#6b7280'}}>Rating:</span> {b.supplier_rating}★</div>
          </div>
          <button style={{width:'100%', padding:'0.5rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>Override with this supplier</button>
        </div>)}
      </div>
      <div style={{display:'flex', gap:'1rem', justifyContent:'flex-end'}}>
        <button onClick={onClose} style={{padding:'0.5rem 1rem', background:'#e5e7eb', border:'none', borderRadius:'0.375rem', cursor:'pointer'}}>Close</button>
      </div>
    </div>
  </div>;
}
