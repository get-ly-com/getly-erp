'use client';

import React, { useState } from 'react';

export default function LoginPage() {
  const [email, setEmail] = useState('demo@get-ly.com');
  const [password, setPassword] = useState('');
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState('');
  const [step, setStep] = useState<'login' | 'forgot' | 'info'>('login');

  const handleLogin = async (e: React.FormEvent) => {
    e.preventDefault();
    setError('');
    setLoading(true);

    try {
      // Call the auth endpoint - will be rewritten to backend by Next.js
      const response = await fetch('/api/auth/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email, password })
      });

      if (!response.ok) {
        const data = await response.json();
        throw new Error(data.error || 'Login failed');
      }

      // On success, redirect to dashboard
      window.location.href = '/dashboard/today';
    } catch (err) {
      setError(err instanceof Error ? err.message : 'Login failed. Please try again.');
    } finally {
      setLoading(false);
    }
  };

  return (
    <div style={{
      minHeight: '100vh',
      background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
      display: 'flex',
      alignItems: 'center',
      justifyContent: 'center',
      fontFamily: 'system-ui, -apple-system, sans-serif',
      padding: '20px'
    }}>
      <div style={{
        background: 'white',
        borderRadius: '12px',
        boxShadow: '0 20px 60px rgba(0,0,0,0.3)',
        padding: '40px',
        maxWidth: '400px',
        width: '100%'
      }}>
        {/* Logo */}
        <div style={{ textAlign: 'center', marginBottom: '30px' }}>
          <div style={{ fontSize: '48px', marginBottom: '10px' }}>🚀</div>
          <h1 style={{ margin: '0 0 5px 0', color: '#333', fontSize: '28px' }}>
            Get-ly Platform
          </h1>
          <p style={{ margin: 0, color: '#666', fontSize: '14px' }}>
            Enterprise ERP & Godmode Systems
          </p>
        </div>

        {step === 'login' && (
          <form onSubmit={handleLogin}>
            {/* Email Input */}
            <div style={{ marginBottom: '20px' }}>
              <label style={{
                display: 'block',
                marginBottom: '8px',
                color: '#333',
                fontWeight: 'bold',
                fontSize: '14px'
              }}>
                Email Address
              </label>
              <input
                type="email"
                value={email}
                onChange={(e) => setEmail(e.target.value)}
                placeholder="demo@get-ly.com"
                style={{
                  width: '100%',
                  padding: '12px',
                  border: '1px solid #d1d5db',
                  borderRadius: '6px',
                  fontSize: '14px',
                  boxSizing: 'border-box',
                  fontFamily: 'inherit'
                }}
                required
              />
            </div>

            {/* Password Input */}
            <div style={{ marginBottom: '10px' }}>
              <label style={{
                display: 'block',
                marginBottom: '8px',
                color: '#333',
                fontWeight: 'bold',
                fontSize: '14px'
              }}>
                Password
              </label>
              <input
                type="password"
                value={password}
                onChange={(e) => setPassword(e.target.value)}
                placeholder="Enter your password"
                style={{
                  width: '100%',
                  padding: '12px',
                  border: '1px solid #d1d5db',
                  borderRadius: '6px',
                  fontSize: '14px',
                  boxSizing: 'border-box',
                  fontFamily: 'inherit'
                }}
              />
            </div>

            {/* Forgot Password Link */}
            <div style={{ marginBottom: '20px' }}>
              <button
                type="button"
                onClick={() => setStep('forgot')}
                style={{
                  background: 'none',
                  border: 'none',
                  color: '#667eea',
                  cursor: 'pointer',
                  fontSize: '12px',
                  textDecoration: 'none',
                  fontFamily: 'inherit'
                }}
              >
                Forgot password?
              </button>
            </div>

            {/* Error Message */}
            {error && (
              <div style={{
                marginBottom: '20px',
                padding: '12px',
                background: '#fee2e2',
                border: '1px solid #fca5a5',
                borderRadius: '6px',
                color: '#c41d1d',
                fontSize: '14px'
              }}>
                {error}
              </div>
            )}

            {/* Login Button */}
            <button
              type="submit"
              disabled={loading}
              style={{
                width: '100%',
                padding: '12px',
                background: loading ? '#ccc' : 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
                color: 'white',
                border: 'none',
                borderRadius: '6px',
                fontSize: '16px',
                fontWeight: 'bold',
                cursor: loading ? 'not-allowed' : 'pointer',
                marginBottom: '15px',
                fontFamily: 'inherit'
              }}
            >
              {loading ? 'Signing in...' : 'Sign In'}
            </button>
          </form>
        )}

        {step === 'forgot' && (
          <div>
            <p style={{ color: '#666', marginBottom: '20px', fontSize: '14px' }}>
              Enter your email to reset your password.
            </p>
            <input
              type="email"
              placeholder="demo@get-ly.com"
              style={{
                width: '100%',
                padding: '12px',
                border: '1px solid #d1d5db',
                borderRadius: '6px',
                fontSize: '14px',
                marginBottom: '15px',
                boxSizing: 'border-box',
                fontFamily: 'inherit'
              }}
            />
            <button
              style={{
                width: '100%',
                padding: '12px',
                background: 'linear-gradient(135deg, #667eea 0%, #764ba2 100%)',
                color: 'white',
                border: 'none',
                borderRadius: '6px',
                fontSize: '16px',
                fontWeight: 'bold',
                cursor: 'pointer',
                marginBottom: '10px',
                fontFamily: 'inherit'
              }}
            >
              Send Reset Link
            </button>
            <button
              type="button"
              onClick={() => setStep('login')}
              style={{
                width: '100%',
                padding: '12px',
                background: '#f3f4f6',
                color: '#333',
                border: 'none',
                borderRadius: '6px',
                fontSize: '14px',
                cursor: 'pointer',
                fontFamily: 'inherit'
              }}
            >
              Back to Login
            </button>
          </div>
        )}

        {/* Demo Info */}
        <div style={{
          marginTop: '30px',
          padding: '20px',
          background: '#ecfdf5',
          borderRadius: '8px',
          borderLeft: '4px solid #10b981'
        }}>
          <div style={{ fontWeight: 'bold', color: '#10b981', marginBottom: '8px' }}>
            📌 Demo Account
          </div>
          <div style={{ fontSize: '12px', color: '#666' }}>
            <div>Email: <strong>demo@get-ly.com</strong></div>
            <div>Status: <strong>Production Account</strong></div>
            <div>Linked to: <strong>Amelia Hart (HR Employee)</strong></div>
            <div style={{ marginTop: '8px' }}>
              ✓ All 16 Godmode Systems<br/>
              ✓ 97+ Modules<br/>
              ✓ 189 Countries<br/>
              ✓ 1,350 Industries
            </div>
          </div>
        </div>

        {/* Footer */}
        <div style={{
          marginTop: '30px',
          textAlign: 'center',
          fontSize: '12px',
          color: '#999'
        }}>
          <p>Secure login powered by Supabase</p>
          <p>Protected by enterprise-grade encryption</p>
        </div>
      </div>
    </div>
  );
}
