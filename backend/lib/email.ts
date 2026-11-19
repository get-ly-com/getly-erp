import nodemailer from 'nodemailer';

// Initialize email transporter
const transporter = nodemailer.createTransport({
  host: process.env.SMTP_HOST,
  port: parseInt(process.env.SMTP_PORT || '587'),
  secure: process.env.SMTP_SECURE === 'true', // true for 465, false for other ports
  auth: {
    user: process.env.SMTP_USER,
    pass: process.env.SMTP_PASSWORD,
  },
});

// Verify connection
transporter.verify((error, success) => {
  if (error) {
    console.error('SMTP connection error:', error);
  } else {
    console.log('✅ SMTP connection ready');
  }
});

export interface EmailOptions {
  to: string;
  subject: string;
  html: string;
  text?: string;
}

export async function sendEmail(options: EmailOptions): Promise<boolean> {
  try {
    const result = await transporter.sendMail({
      from: process.env.SMTP_FROM || 'one@get-ly.com',
      ...options,
    });

    console.log(`✅ Email sent to ${options.to}:`, result.messageId);
    return true;
  } catch (error) {
    console.error(`❌ Failed to send email to ${options.to}:`, error);
    return false;
  }
}

// Email Templates

export function getWelcomeEmailTemplate(email: string, signupLink: string): EmailOptions {
  return {
    to: email,
    subject: '🚀 Welcome to Get-ly AI - Your Access Link Inside',
    html: `
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; line-height: 1.6; color: #333; }
    .container { max-width: 600px; margin: 0 auto; padding: 20px; }
    .header { background: linear-gradient(135deg, #4287f5 0%, #00d4ff 100%); color: white; padding: 40px; text-align: center; border-radius: 8px 8px 0 0; }
    .header h1 { margin: 0; font-size: 28px; }
    .content { background: #f9f9f9; padding: 40px; border-radius: 0 0 8px 8px; }
    .cta-button { display: inline-block; background: linear-gradient(135deg, #4287f5 0%, #2563eb 100%); color: white; padding: 14px 32px; text-decoration: none; border-radius: 6px; font-weight: 600; margin: 20px 0; }
    .stats { display: grid; grid-template-columns: repeat(2, 1fr); gap: 20px; margin: 30px 0; }
    .stat { background: white; padding: 20px; border-radius: 6px; text-align: center; }
    .stat-number { font-size: 24px; font-weight: 800; color: #4287f5; }
    .stat-label { font-size: 12px; color: #999; text-transform: uppercase; }
    .footer { text-align: center; padding: 20px; color: #999; font-size: 12px; }
    .divider { border-bottom: 1px solid #ddd; margin: 30px 0; }
  </style>
</head>
<body>
  <div class="container">
    <div class="header">
      <h1>🚀 Welcome to Get-ly AI</h1>
      <p>I'm your autonomous business co-founder</p>
    </div>

    <div class="content">
      <p>Hi ${email},</p>

      <p>You're in! You've joined 5,000+ founders who are automating their entire businesses with Get-ly AI.</p>

      <p>Here's what's next:</p>

      <center>
        <a href="${signupLink}" class="cta-button">Activate Your Free Account</a>
      </center>

      <p style="text-align: center; color: #999; font-size: 12px;">Or copy this link: ${signupLink}</p>

      <div class="divider"></div>

      <h2>What You're Getting</h2>
      <div class="stats">
        <div class="stat">
          <div class="stat-number">50</div>
          <div class="stat-label">Built-in Modules</div>
        </div>
        <div class="stat">
          <div class="stat-number">12</div>
          <div class="stat-label">AI Agents</div>
        </div>
        <div class="stat">
          <div class="stat-number">100</div>
          <div class="stat-label">Countries</div>
        </div>
        <div class="stat">
          <div class="stat-number">$0</div>
          <div class="stat-label">Setup Cost</div>
        </div>
      </div>

      <div class="divider"></div>

      <h3>What Get-ly AI Does</h3>
      <ul>
        <li>✅ Closes month-end books in 4 hours (not 3 weeks)</li>
        <li>✅ Automates payroll across 100+ countries</li>
        <li>✅ Reconciles invoices instantly</li>
        <li>✅ Forecasts cash flow in real-time</li>
        <li>✅ Files taxes automatically</li>
        <li>✅ Tracks inventory movements</li>
        <li>✅ Manages collections</li>
        <li>✅ And 42 more things</li>
      </ul>

      <p><strong>Your AI co-founder works 24/7. You get your life back.</strong></p>

      <div class="divider"></div>

      <h3>Questions?</h3>
      <p>Reply to this email anytime. We read every message.</p>

      <p style="margin-top: 40px; color: #999; font-size: 12px;">
        Sent by Get-ly AI • one@get-ly.com<br>
        <a href="https://get-ly.com/privacy" style="color: #4287f5; text-decoration: none;">Privacy Policy</a> •
        <a href="https://get-ly.com/terms" style="color: #4287f5; text-decoration: none;">Terms</a>
      </p>
    </div>
  </div>
</body>
</html>
    `,
    text: `
Welcome to Get-ly AI!

You're in! You've joined 5,000+ founders automating their businesses.

Activate your account: ${signupLink}

What you're getting:
- 50 built-in modules (accounting, HR, CRM, inventory, payroll, etc)
- 12 AI agents working 24/7
- 100 countries with local compliance
- $0 setup cost
- Month-end close in 4 hours

Your AI co-founder works while you sleep.

Questions? Reply to this email.

Get-ly AI Team
one@get-ly.com
    `,
  };
}

export function getFollowupEmailTemplate(email: string, featureName: string): EmailOptions {
  return {
    to: email,
    subject: `📊 Did You Know? Get-ly AI Does ${featureName}`,
    html: `
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; line-height: 1.6; color: #333; }
    .container { max-width: 600px; margin: 0 auto; padding: 20px; }
    .content { background: #f9f9f9; padding: 40px; border-radius: 8px; }
    .highlight { background: linear-gradient(135deg, rgba(66, 135, 245, 0.1) 0%, rgba(0, 212, 255, 0.1) 100%); padding: 20px; border-left: 4px solid #4287f5; border-radius: 4px; }
  </style>
</head>
<body>
  <div class="container">
    <div class="content">
      <p>Hi ${email},</p>

      <p>Most founders don't realize Get-ly AI handles ${featureName} automatically.</p>

      <div class="highlight">
        <p><strong>While you sleep, your AI co-founder:</strong></p>
        <ul>
          <li>Processes data 24/7</li>
          <li>Catches exceptions</li>
          <li>Files reports</li>
          <li>Sends alerts</li>
          <li>Forecasts trends</li>
        </ul>
      </div>

      <p>No setup. No configuration. It just works.</p>

      <p>Start building: https://app.get-ly.com</p>

      <p style="color: #999; font-size: 12px; margin-top: 40px;">
        Get-ly AI • one@get-ly.com
      </p>
    </div>
  </div>
</body>
</html>
    `,
  };
}

export function getUrgencyEmailTemplate(email: string): EmailOptions {
  return {
    to: email,
    subject: '⏰ Early access spots filling fast (1,247 left)',
    html: `
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, sans-serif; line-height: 1.6; color: #333; }
    .container { max-width: 600px; margin: 0 auto; padding: 20px; }
    .warning { background: #fff3cd; border: 1px solid #ffc107; padding: 20px; border-radius: 8px; }
    .cta-button { display: inline-block; background: #ff3d3d; color: white; padding: 14px 32px; text-decoration: none; border-radius: 6px; font-weight: 600; }
  </style>
</head>
<body>
  <div class="container">
    <div class="warning">
      <h2>⏰ Heads up!</h2>
      <p>You signed up for Get-ly AI early access, but haven't created your account yet.</p>

      <p><strong>Early access spots are filling up.</strong></p>

      <p>Only 1,247 free spots remaining for founders who launch this month.</p>

      <center style="margin: 30px 0;">
        <a href="https://app.get-ly.com/signup" class="cta-button">Claim Your Spot Now</a>
      </center>

      <p style="color: #666;">After these spots fill, new signups go on a 30-day waitlist.</p>
    </div>
  </div>
</body>
</html>
    `,
  };
}
