import { useEffect, useState } from 'react';
import AppShell, { useAccount } from '@/components/AppShell';
import PageHead from '@/components/PageHead';
import Skeleton from '@/components/Skeleton';
import { rpc } from '@/lib/db';
import { money } from '@/lib/api';

export default function FinancingPortal() {
  const { tenant } = useAccount();
  const [loans, setLoans] = useState<any[]>([]);
  const [cashflow, setCashflow] = useState<any>(null);
  const [loading, setLoading] = useState(true);
  const [showFinancing, setShowFinancing] = useState(false);

  useEffect(() => {
    if (!tenant) return;
    Promise.all([
      rpc('capital.get_active_loans', { p_tenant: tenant }),
      rpc('capital.get_cashflow_forecast', { p_tenant: tenant })
    ]).then(([l, c]) => {
      setLoans(l || []);
      setCashflow(c || {});
      setLoading(false);
    });
  }, [tenant]);

  if (loading) return <AppShell><Skeleton/></AppShell>;

  return <AppShell>
    <PageHead title="Supply Chain Capital" subtitle="Working capital optimization & financing" />
    
    <div style={{display:'grid', gridTemplateColumns:'repeat(auto-fit, minmax(200px, 1fr))', gap:'1rem', marginBottom:'2rem'}}>
      <Card label="Available Financing" value={money(cashflow.available_credit || 0)} color="#10b981"/>
      <Card label="Active Loans" value={loans.length} color="#3b82f6"/>
      <Card label="Cash Freed (60d)" value={money(cashflow.cash_freed_60d || 0)} color="#8b5cf6"/>
      <Card label="Interest Saved (YTD)" value={money(cashflow.interest_saved_ytd || 0)} color="#f59e0b"/>
    </div>

    <div style={{display:'grid', gridTemplateColumns:'2fr 1fr', gap:'2rem', marginBottom:'2rem'}}>
      <div>
        <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>💳 Active Loans ({loans.length})</h2>
        <div style={{display:'grid', gap:'1rem'}}>
          {loans.map((l, i) => <LoanCard key={i} loan={l}/>)}
        </div>
      </div>
      
      <div>
        <h2 style={{fontSize:'1.25rem', fontWeight:'bold', marginBottom:'1rem'}}>⚡ Quick Actions</h2>
        <div style={{display:'grid', gap:'1rem'}}>
          <button onClick={()=>setShowFinancing(true)} style={{width:'100%', padding:'1rem', background:'#3b82f6', color:'white', border:'none', borderRadius:'0.75rem', cursor:'pointer', fontWeight:'600', fontSize:'1rem'}}>+ New Financing</button>
          <button style={{width:'100%', padding:'1rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.75rem', cursor:'pointer', fontWeight:'600'}}>Payment Terms</button>
          <button style={{width:'100%', padding:'1rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.75rem', cursor:'pointer', fontWeight:'600'}}>Cash Flow Report</button>
        </div>
      </div>
    </div>

    {showFinancing && <FinancingModal onClose={()=>setShowFinancing(false)}/>}
  </AppShell>;
}

function Card({label, value, color}: any) {
  return <div style={{padding:'1.5rem', background:'white', border:'1px solid #e5e7eb', borderLeft:4px solid , borderRadius:'0.75rem'}}>
    <div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.5rem'}}>{label}</div>
    <div style={{fontSize:'1.75rem', fontWeight:'bold'}}>{value}</div>
  </div>;
}

function LoanCard({loan}: any) {
  return <div style={{padding:'1rem', background:'white', border:'1px solid #e5e7eb', borderRadius:'0.75rem'}}>
    <div style={{display:'flex', justifyContent:'space-between', marginBottom:'0.75rem'}}>
      <span style={{fontWeight:'600'}}>{loan.po_number}</span>
      <span style={{fontSize:'0.875rem', background:'#dbeafe', color:'#1e40af', padding:'0.25rem 0.75rem', borderRadius:'0.25rem'}}>{loan.status}</span>
    </div>
    <div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.5rem'}}>Amount: {money(loan.amount)}</div>
    <div style={{fontSize:'0.875rem', color:'#6b7280', marginBottom:'0.75rem'}}>Rate: {loan.interest_rate}%</div>
    <div style={{background:'#f3f4f6', borderRadius:'0.375rem', padding:'0.5rem'}}>
      <div style={{fontSize:'0.75rem', display:'flex', justifyContent:'space-between'}}>
        <span>Progress</span>
        <span>{loan.repayment_progress}%</span>
      </div>
      <div style={{height:'4px', background:'#e5e7eb', borderRadius:'2px', marginTop:'0.25rem', overflow:'hidden'}}><div style={{height:'100%', width:${loan.repayment_progress}%, background:'#3b82f6'}}/></div>
    </div>
  </div>;
}

function FinancingModal({onClose}: any) {
  const [amount, setAmount] = useState('');
  const [term, setTerm] = useState('30');

  return <div style={{position:'fixed', inset:'0', background:'rgba(0,0,0,0.5)', display:'flex', alignItems:'center', justifyContent:'center', zIndex:'50'}}>
    <div style={{background:'white', borderRadius:'0.75rem', padding:'2rem', maxWidth:'500px', width:'90%'}}>
      <h2 style={{fontSize:'1.5rem', fontWeight:'bold', marginBottom:'1.5rem'}}>Request Financing</h2>
      <div style={{marginBottom:'1rem'}}>
        <label style={{display:'block', fontSize:'0.875rem', fontWeight:'600', marginBottom:'0.5rem'}}>Amount</label>
        <input type="number" value={amount} onChange={e=>setAmount(e.target.value)} placeholder="Enter amount" style={{width:'100%', padding:'0.75rem', border:'1px solid #d1d5db', borderRadius:'0.375rem'}}/>
      </div>
      <div style={{marginBottom:'1rem'}}>
        <label style={{display:'block', fontSize:'0.875rem', fontWeight:'600', marginBottom:'0.5rem'}}>Payment Terms</label>
        <select value={term} onChange={e=>setTerm(e.target.value)} style={{width:'100%', padding:'0.75rem', border:'1px solid #d1d5db', borderRadius:'0.375rem'}}>
          <option value="30">30 days</option>
          <option value="60">60 days</option>
          <option value="90">90 days</option>
        </select>
      </div>
      <div style={{background:'#f0f9ff', border:'1px solid #bfdbfe', borderRadius:'0.5rem', padding:'1rem', marginBottom:'1.5rem'}}>
        <div style={{fontSize:'0.875rem', color:'#1e40af'}}><strong>Estimated Rate:</strong> 2.5% annual</div>
        <div style={{fontSize:'0.875rem', color:'#1e40af', marginTop:'0.5rem'}}><strong>Monthly Cost:</strong> approx. \</div>
      </div>
      <div style={{display:'flex', gap:'1rem'}}>
        <button onClick={onClose} style={{flex:1, padding:'0.75rem', background:'#f3f4f6', border:'1px solid #d1d5db', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>Cancel</button>
        <button onClick={onClose} style={{flex:1, padding:'0.75rem', background:'#3b82f6', color:'white', border:'none', borderRadius:'0.375rem', cursor:'pointer', fontWeight:'600'}}>Request Financing</button>
      </div>
    </div>
  </div>;
}
