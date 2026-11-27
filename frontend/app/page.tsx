export default function Home() {
  return (
    <main style={{padding: '40px', fontFamily: 'system-ui', textAlign: 'center'}}>
      <h1>🚀 Get-ly Platform</h1>
      <p>Production deployment successful</p>
      <p style={{color: '#666', marginTop: '20px', fontSize: '14px'}}>
        Backend API: Available at /api<br/>
        Database: Connected to Supabase<br/>
        Status: Live
      </p>
    </main>
  );
}
