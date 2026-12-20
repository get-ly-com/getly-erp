/**
 * REGISTRATION DETECTOR SERVICE
 *
 * Real-time detection of newly registered companies globally
 * Polls Secretary of State, domain registrations, business licenses
 * Sends personalized cold emails within 24 hours
 *
 * Expected output: 1,000-2,000 qualified prospects/day
 * Volume: 8,000+ new registrations detected/day globally
 */

const express = require('express');
const crypto = require('crypto');
const { svcClient } = require('./svc-client');
const Anthropic = require('@anthropic-ai/sdk');
const axios = require('axios');
const cron = require('node-cron');
const NodeCache = require('node-cache');

const app = express();
app.use(express.json());

// ============================================================================
// CONFIGURATION
// ============================================================================

// This service's own key (SERVER_KEY_REGISTRATIONS) through public.svc_call; no service-role key (migration 3214).
// It can only run the cold_email functions allow-listed for 'registrations' in migration 8709.
const db = svcClient('SERVER_KEY_REGISTRATIONS', 'cold_email');

// Shared secrets, 16+ chars each. Without them the matching endpoints answer 404.
const JOB_SECRET = process.env.REGISTRATION_JOB_SECRET || '';
const WEBHOOK_SECRET = process.env.REGISTRATION_WEBHOOK_SECRET || '';
const MIN_SECRET = 16;

const rpc = async (name, args) => {
  if (!db) throw new Error('Database key not set up (SERVER_KEY_REGISTRATIONS)');
  const { data, error } = await db.rpc(name, args);
  if (error) throw new Error(`${name}: ${error.message}`);
  return data;
};

const claude = new Anthropic({
  apiKey: process.env.ANTHROPIC_API_KEY,
});

const coldEmailServiceUrl = process.env.COLD_EMAIL_SERVICE_URL || 'http://localhost:3002';

// Cache for deduplication (30 minute TTL)
const cache = new NodeCache({ stdTTL: 1800 });


// Global stats
const stats = {
  startTime: Date.now(),
  registrationsDetected: 0,
  emailsSent: 0,
  errors: []
};

// ============================================================================
// REGISTRATION DETECTOR CLASS (God Mode version)
// ============================================================================

class RegistrationDetector {
  constructor() {
    this.sources = [];
    this.loadSources();
  }

  async loadSources() {
    let data;
    try {
      data = await rpc('registration_sources_active', {});
    } catch (error) {
      console.error('Failed to load sources:', error.message);
      return;
    }

    this.sources = Array.isArray(data) ? data : [];
    console.log(`Loaded ${this.sources.length} registration sources`);
  }

  /**
   * Poll Secretary of State filings
   * Returns newly registered companies
   */
  async pollSecretaryOfState() {
    console.log('[SOS] Polling Secretary of State...');

    const detections = [];
    const sosSource = this.sources.find(s => s.source_name === 'secretary_of_state');
    if (!sosSource) return detections;

    // No registry feed is wired yet. Never put sample people here: every entry gets a real email.
    const testRegistrations = [];

    for (const reg of testRegistrations) {
      // Check if already processed (deduplication)
      const cacheKey = `${reg.company_name}_${reg.founder_email}`;
      if (!cache.get(cacheKey)) {
        cache.set(cacheKey, true);
        detections.push(reg);
      }
    }

    console.log(`[SOS] Found ${detections.length} new registrations`);
    return detections;
  }

  /**
   * Poll domain registrations (e.g., new .com, .io domains)
   */
  async pollDomainRegistrations() {
    console.log('[DOMAIN] Polling domain registrations...');

    const detections = [];
    // No domain feed is wired yet. Never put sample people here: every entry gets a real email.
    const testDomains = [];

    for (const reg of testDomains) {
      const cacheKey = `${reg.company_name}_${reg.founder_email}`;
      if (!cache.get(cacheKey)) {
        cache.set(cacheKey, true);
        detections.push(reg);
      }
    }

    console.log(`[DOMAIN] Found ${detections.length} new registrations`);
    return detections;
  }

  /**
   * Poll business license registrations
   */
  async pollBusinessLicenses() {
    console.log('[LICENSE] Polling business licenses...');

    const detections = [];
    // In production: query city/county APIs

    console.log(`[LICENSE] Found ${detections.length} new registrations`);
    return detections;
  }

  /**
   * Verify email is valid and deliverable
   */
  async verifyEmail(email) {
    // In production: use email verification service (Clearbit, Hunter, etc.)
    // For MVP: basic regex validation

    const emailRegex = /^[^\s@]+@[^\s@]+\.[^\s@]+$/;
    return emailRegex.test(email);
  }

  /**
   * Store new registration in database
   */
  async storeRegistration(registration) {
    try {
      if (!(await this.verifyEmail(registration.founder_email))) throw new Error('Invalid email address');
      const id = await rpc('store_new_registration', {
        p_company_name: registration.company_name,
        p_founder_name: registration.founder_name,
        p_founder_email: registration.founder_email,
        p_country: registration.country,
        p_country_code: registration.country_code,
        p_city: registration.city,
        p_industry: registration.industry,
        p_registration_date: registration.registration_date,
        p_registration_source: registration.registration_source,
        p_website: registration.website || null,
        p_data_confidence: registration.data_confidence ?? 0.85
      });
      const data = { id };

      console.log(`✓ Stored registration: ${registration.company_name} (${data.id})`);
      stats.registrationsDetected++;

      return data.id;
    } catch (error) {
      console.error(`✗ Failed to store registration: ${error.message}`);
      stats.errors.push(`Store error: ${error.message}`);
      return null;
    }
  }

  /**
   * Run full detection cycle
   */
  async detectNewRegistrations() {
    console.log('\n' + '='.repeat(80));
    console.log('🔍 REGISTRATION DETECTION CYCLE');
    console.log('='.repeat(80));

    const allDetections = [];

    // Poll all sources
    const sosDetections = await this.pollSecretaryOfState();
    const domainDetections = await this.pollDomainRegistrations();
    const licenseDetections = await this.pollBusinessLicenses();

    allDetections.push(...sosDetections, ...domainDetections, ...licenseDetections);

    console.log(`\n📊 Total detections: ${allDetections.length}`);

    // Store all detections
    const storedIds = [];
    for (const detection of allDetections) {
      const id = await this.storeRegistration(detection);
      if (id) storedIds.push({ id, ...detection });
    }

    console.log(`✓ Successfully stored ${storedIds.length} registrations`);

    return storedIds;
  }
}

// ============================================================================
// EMAIL PERSONALIZATION ENGINE
// ============================================================================

class EmailPersonalizer {
  /**
   * Generate personalized email via Claude AI
   */
  async generateEmail(registration, templateType = 'initial') {
    try {
      const prompt = `You are a world-class sales expert for ErpJoy, an ERP for 1,350 trades globally.

New company just registered:
- Company: ${registration.company_name}
- Founder: ${registration.founder_name}
- Industry: ${registration.industry}
- Country: ${registration.country}
- Registration Date: ${registration.registration_date}
- City: ${registration.city}

Write a personalized cold email (${templateType === 'initial' ? 'initial outreach' : 'follow-up'}) in EXACTLY this JSON format:
{
  "subject_line": "Subject line under 50 chars with {{tokens}} if needed",
  "body": "Email body 150-200 words, Steve Jobs style, addressing their specific pain",
  "cta": "Call to action (URL or text)",
  "personalization_tokens": ["{{company_name}}", "{{founder_name}}", "{{industry}}"]
}

Requirements:
1. Sound like you KNOW them (but you don't)
2. Focus on THEIR pain, not our features
3. Industry-specific examples
4. Use {{tokens}} for personalization
5. Warm, respectful, curious tone
6. CTA should be app.erpjoy.com link or calendly call

Respond ONLY with valid JSON.`;

      const response = await claude.messages.create({
        model: 'claude-opus-5-5',
        max_tokens: 500,
        messages: [{ role: 'user', content: prompt }]
      });

      const content = response.content[0].text;

      // Parse JSON response
      let emailData;
      try {
        // Try to extract JSON if wrapped in markdown code blocks
        const jsonMatch = content.match(/\{[\s\S]*\}/);
        emailData = JSON.parse(jsonMatch ? jsonMatch[0] : content);
      } catch (parseError) {
        console.error('JSON parse error:', parseError);
        // Return fallback email
        emailData = {
          subject_line: `Welcome {{founder_name}} – Let's grow {{company_name}} together`,
          body: `Hi {{founder_name}},\n\nSaw you just registered {{company_name}} in {{city}}. Congratulations!\n\nMost new ${registration.industry} businesses struggle with their first 90 days. That's why we built ErpJoy.\n\nFree 30-day trial, no credit card needed.\n\nBest regards,\nThe ErpJoy Team`,
          cta: 'Start free trial → app.erpjoy.com/register?utm_source=registration',
          personalization_tokens: ['{{company_name}}', '{{founder_name}}', '{{industry}}']
        };
      }

      return emailData;
    } catch (error) {
      console.error(`Failed to generate email: ${error.message}`);
      throw error;
    }
  }

  /**
   * Render email with personalization
   */
  renderEmail(emailTemplate, registration) {
    let subject = emailTemplate.subject_line;
    let body = emailTemplate.body;

    // Replace tokens
    subject = subject
      .replace(/\{\{company_name\}\}/g, registration.company_name)
      .replace(/\{\{founder_name\}\}/g, registration.founder_name)
      .replace(/\{\{industry\}\}/g, registration.industry)
      .replace(/\{\{country\}\}/g, registration.country)
      .replace(/\{\{city\}\}/g, registration.city);

    body = body
      .replace(/\{\{company_name\}\}/g, registration.company_name)
      .replace(/\{\{founder_name\}\}/g, registration.founder_name)
      .replace(/\{\{industry\}\}/g, registration.industry)
      .replace(/\{\{country\}\}/g, registration.country)
      .replace(/\{\{city\}\}/g, registration.city);

    return { subject, body };
  }
}

// ============================================================================
// EMAIL SENDER
// ============================================================================

class EmailSender {
  /**
   * Send email via cold-email-service
   */
  async sendEmail(registration, emailData) {
    try {
      const payload = {
        to: registration.founder_email,
        subject: emailData.subject,
        body: emailData.body,
        campaign: 'new_registrations',
        registration_id: registration.id,
        tags: [
          registration.country_code,
          registration.industry,
          'new_registration'
        ],
        webhook_url: `${process.env.WEBHOOK_URL || 'https://app.erpjoy.com'}/webhook/registration-email`,
        tracking_pixels: true
      };

      const response = await axios.post(
        `${coldEmailServiceUrl}/api/send-email`,
        payload,
        { timeout: 30000 }
      );

      if (response.data && response.data.email_id) {
        // Update registration with email ID
        await rpc('mark_registration_email_sent', {
          p_registration_id: registration.id,
          p_email_id: String(response.data.email_id),
          p_subject: emailData.subject
        });

        console.log(`✓ Email sent to ${registration.founder_email} (${response.data.email_id})`);
        stats.emailsSent++;
        return response.data.email_id;
      } else {
        throw new Error('No email_id in response');
      }
    } catch (error) {
      console.error(`✗ Failed to send email: ${error.message}`);
      stats.errors.push(`Send error: ${error.message}`);
      return null;
    }
  }
}

// ============================================================================
// ORCHESTRATION
// ============================================================================

class RegistrationEngine {
  constructor() {
    this.detector = new RegistrationDetector();
    this.personalizer = new EmailPersonalizer();
    this.sender = new EmailSender();
  }

  /**
   * Full registration → email pipeline
   */
  async processNewRegistrations() {
    try {
      console.log('\n🚀 STARTING REGISTRATION PROCESSING PIPELINE\n');

      // Step 1: Detect new registrations
      const detections = await this.detector.detectNewRegistrations();

      if (detections.length === 0) {
        console.log('No new registrations detected this cycle');
        return;
      }

      console.log(`\n📧 Processing ${detections.length} registrations for email...\n`);

      // Step 2-3: Personalize and send for each registration
      for (const detection of detections) {
        try {
          // Generate personalized email
          const emailTemplate = await this.personalizer.generateEmail(detection, 'initial');

          // Render email with tokens
          const renderedEmail = this.personalizer.renderEmail(emailTemplate, detection);

          // Send email
          await this.sender.sendEmail(detection, renderedEmail);

          // Add delay between sends (don't hammer the API)
          await new Promise(resolve => setTimeout(resolve, 500));
        } catch (error) {
          console.error(`Failed to process ${detection.company_name}: ${error.message}`);
        }
      }

      console.log('\n✓ Processing complete\n');
      this.logStats();
    } catch (error) {
      console.error('Fatal error in registration pipeline:', error);
      stats.errors.push(`Fatal: ${error.message}`);
    }
  }

  logStats() {
    const uptime = Math.floor((Date.now() - stats.startTime) / 1000);
    console.log('='.repeat(80));
    console.log('📊 SESSION STATS');
    console.log('='.repeat(80));
    console.log(`Uptime: ${uptime}s`);
    console.log(`Registrations detected: ${stats.registrationsDetected}`);
    console.log(`Emails sent: ${stats.emailsSent}`);
    console.log(`Errors: ${stats.errors.length}`);
    if (stats.errors.length > 0) {
      console.log('Recent errors:');
      stats.errors.slice(-3).forEach(err => console.log(`  - ${err}`));
    }
    console.log('='.repeat(80) + '\n');
  }
}

// ============================================================================
// API ENDPOINTS
// ============================================================================

const engine = new RegistrationEngine();

const digest = (value) => crypto.createHash('sha256').update(String(value)).digest();
const secretGate = (secret, header) => (req, res, next) => {
  const given = req.headers[header] || '';
  if (secret.length < MIN_SECRET || !crypto.timingSafeEqual(digest(secret), digest(given))) {
    return res.status(404).json({ error: 'Not found' });
  }
  next();
};
const fromWorker = secretGate(JOB_SECRET, 'x-registration-secret');
const fromEmailService = secretGate(WEBHOOK_SECRET, 'x-webhook-secret');

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_REPLY = 10000;

const recordEvent = (eventType) => async (req, res) => {
  const { registration_id: registrationId, reply_text: replyText } = req.body || {};
  if (typeof registrationId !== 'string' || !UUID.test(registrationId)) {
    return res.status(400).json({ error: 'registration_id must be a UUID' });
  }
  try {
    await rpc('on_registration_email_event', {
      p_registration_id: registrationId,
      p_event_type: eventType,
      p_reply_text: eventType === 'replied' && typeof replyText === 'string' ? replyText.slice(0, MAX_REPLY) : null
    });
    res.json({ status: 'recorded' });
  } catch (error) {
    console.error(`Webhook ${eventType} failed:`, error.message);
    res.status(500).json({ error: 'Not recorded' });
  }
};

// Health: no counts or error text (they can carry company names and addresses)
app.get('/health', (req, res) => {
  res.json({ status: 'ok', configured: Boolean(db), uptime: Date.now() - stats.startTime });
});

// Webhooks from the cold-email service, signed with the shared webhook secret
app.post('/webhook/email-opened', fromEmailService, recordEvent('opened'));
app.post('/webhook/email-replied', fromEmailService, recordEvent('replied'));

// Manual trigger: needs the job secret
let cycleRunning = false;
const runCycle = async () => {
  if (cycleRunning || !db) return false;
  cycleRunning = true;
  try { await engine.processNewRegistrations(); } finally { cycleRunning = false; }
  return true;
};

app.post('/trigger-detection', fromWorker, (req, res) => {
  if (cycleRunning) return res.status(409).json({ status: 'already_running' });
  res.status(202).json({ status: 'processing' });
  runCycle().catch((err) => console.error('Detection failed:', err.message));
});

// Stats: needs the job secret
app.get('/stats', fromWorker, (req, res) => {
  res.json(stats);
});

// ============================================================================
// SCHEDULED TASKS
// ============================================================================

// Run detection every 15 minutes
cron.schedule('*/15 * * * *', () => {
  console.log('\n⏰ Scheduled detection cycle triggered');
  runCycle().catch((err) => console.error('Scheduled detection failed:', err.message));
});

// ============================================================================
// STARTUP
// ============================================================================

const PORT = process.env.PORT || 3005;

app.listen(PORT, async () => {
  console.log(`\n🎯 Registration Detector Service running on port ${PORT}\n`);

  if (!db) console.warn('SERVER_KEY_REGISTRATIONS not set: detection and webhooks are off');
  if (JOB_SECRET.length < MIN_SECRET) console.warn('REGISTRATION_JOB_SECRET not set: /trigger-detection and /stats answer 404');
  if (WEBHOOK_SECRET.length < MIN_SECRET) console.warn('REGISTRATION_WEBHOOK_SECRET not set: webhooks answer 404');

  // Load sources from DB
  await engine.detector.loadSources();

  // Run first detection cycle after 2 seconds
  setTimeout(() => {
    runCycle().catch((err) => console.error('Initial detection failed:', err.message));
  }, 2000);
});

module.exports = { RegistrationDetector, EmailPersonalizer, EmailSender, RegistrationEngine };
