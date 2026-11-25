import AppShell from '@/components/AppShell';
import PlatformNav from '@/components/PlatformNav';

export default function SSOSetupPage() {
  return <AppShell><SSOSetup /></AppShell>;
}

function SSOSetup() {
  return (
    <div className="stack">
      <PlatformNav />
      <div className="page-head">
        <h1>SSO setup guide</h1>
        <p className="muted">Enable Single Sign-On for your company domain.</p>
      </div>

      <div className="card stack">
        <h2 style={{ marginTop: 0 }}>1. Vercel environment variables</h2>
        <p>Add these to your Vercel project settings (Settings → Environment Variables):</p>
        <div style={{ background: '#f3f4f6', padding: 12, borderRadius: 8, fontFamily: 'monospace', fontSize: 13, overflowX: 'auto', whiteSpace: 'pre-wrap', wordBreak: 'break-all' }}>
          {`ENABLE_SSO=true
NEXT_PUBLIC_ENABLE_SSO=true
SUPABASE_PROJECT_REF=tgnlwebvbuppafytztym
SUPABASE_ACCESS_TOKEN=[your-service-role-token]
SUPABASE_SERVICE_ROLE_KEY=[your-service-role-key]`}
        </div>
      </div>

      <div className="card stack">
        <h2 style={{ marginTop: 0 }}>2. Get Supabase credentials</h2>
        <ol style={{ margin: '0 0 0 20px' }}>
          <li>Log in to <a href="https://app.supabase.com" target="_blank" rel="noreferrer">Supabase</a></li>
          <li>Select project <code>tgnlwebvbuppafytztym</code></li>
          <li>Go to <strong>Settings → API</strong></li>
          <li>Copy <strong>Project URL</strong> (for future reference)</li>
          <li>Under <strong>Service role secret</strong>, click <strong>Reveal</strong> and copy the key</li>
          <li>Paste as <code>SUPABASE_SERVICE_ROLE_KEY</code> in Vercel</li>
        </ol>
      </div>

      <div className="card stack">
        <h2 style={{ marginTop: 0 }}>3. Create SUPABASE_ACCESS_TOKEN</h2>
        <ol style={{ margin: '0 0 0 20px' }}>
          <li>In Supabase, go to <strong>Settings → Tokens</strong></li>
          <li>Click <strong>Generate new token</strong></li>
          <li>Name it <code>Vercel Deploy</code></li>
          <li>Copy and paste as <code>SUPABASE_ACCESS_TOKEN</code> in Vercel</li>
          <li>Redeploy your Vercel project (or trigger a manual deploy)</li>
        </ol>
      </div>

      <div className="card stack">
        <h2 style={{ marginTop: 0 }}>4. Configure SAML provider</h2>
        <p>Your Get-ly instance supports SAML authentication. To enable it:</p>
        <ul>
          <li>Your company domain manager logs in to <a href="/dashboard/platform">Platform → Settings</a></li>
          <li>Under <strong>Authentication</strong>, toggle <strong>Enforce SSO</strong></li>
          <li>Select your identity provider (Okta, Entra ID, Google Workspace, etc.)</li>
          <li>Add the SAML metadata URL and credentials</li>
          <li>Test: visit <code>/login?sso_required=1</code> to verify the redirect</li>
        </ul>
      </div>

      <div className="card stack">
        <h2 style={{ marginTop: 0 }}>5. License requirement</h2>
        <p>Supabase <strong>Pro plan</strong> required for SAML. Confirm your plan in Supabase Settings → Billing.</p>
      </div>

      <div className="card" style={{ background: '#fef3c7', border: '1px solid #f59e0b', padding: 12, borderRadius: 8 }}>
        <strong>⚠️ Important:</strong> Never commit secrets to git. Use Vercel's encrypted environment variables only. Tokens can be regenerated in Supabase if compromised.
      </div>
    </div>
  );
}
