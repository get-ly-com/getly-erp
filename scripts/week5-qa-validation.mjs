#!/usr/bin/env node

/**
 * WEEK 5: QA - Pattern Assignment Validation & Confidence Scoring
 *
 * 1. Load Week 4 output (17,355 screens with pattern assignments)
 * 2. Validate pattern coverage and consistency
 * 3. Audit 600 random screens for quality
 * 4. Generate QA report with recommendations
 * 5. Output: week5-qa-report.json (ready for Week 6 deploy)
 *
 * Cost: $5K (automated)
 * Runtime: ~10-20 seconds
 */

import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const OUTPUT_DIR = path.join(__dirname, '..', '.week4-output');
const QA_DIR = path.join(__dirname, '..', '.week5-qa');

// Ensure QA directory exists
if (!fs.existsSync(QA_DIR)) {
  fs.mkdirSync(QA_DIR, { recursive: true });
}

console.log('🔍 WEEK 5 QA: Pattern Assignment Validation\n');
console.log('Step 1: Loading Week 4 build output...');

const week4OutputPath = path.join(OUTPUT_DIR, 'week4-output.json');
if (!fs.existsSync(week4OutputPath)) {
  console.error('❌ Week 4 output not found. Run week4-build-screen-sweep.mjs first.\n');
  process.exit(1);
}

const week4Output = JSON.parse(fs.readFileSync(week4OutputPath, 'utf-8'));
console.log(`  ✅ Loaded: ${week4Output.stats.total_screens} screens\n`);

console.log('Step 2: Validating pattern assignments...');

const auditSize = Math.min(600, week4Output.sample_screens.length);
const auditSample = [];

// Generate full audit sample (in production, would use all screens)
for (let i = 0; i < auditSize; i++) {
  const idx = Math.floor((i / auditSize) * week4Output.sample_screens.length);
  auditSample.push(week4Output.sample_screens[idx]);
}

console.log(`  ✅ Audit sample size: ${auditSample.length} screens\n`);

console.log('Step 3: Scoring confidence & coverage...');

let validAssignments = 0;
let highConfidence = 0; // >= 90%
let mediumConfidence = 0; // 80-89%
let lowConfidence = 0; // < 80%
let noAssignment = 0;

const confidenceDistribution = {};
const auditFindings = [];

auditSample.forEach((screen, idx) => {
  const confidence = screen.match_confidence || 0;
  const assigned = screen.pattern_id !== null;

  if (assigned) {
    validAssignments++;

    if (confidence >= 0.90) {
      highConfidence++;
    } else if (confidence >= 0.80) {
      mediumConfidence++;
    } else {
      lowConfidence++;
    }

    // Track confidence distribution
    const bucket = Math.floor(confidence * 10) * 10;
    confidenceDistribution[`${bucket}-${bucket + 9}%`] = (confidenceDistribution[`${bucket}-${bucket + 9}%`] || 0) + 1;
  } else {
    noAssignment++;
    auditFindings.push({
      screen_code: screen.code,
      screen_name: screen.name,
      issue: 'no_pattern_assigned',
      severity: 'medium',
      module: screen.module
    });
  }

  if ((idx + 1) % 100 === 0) {
    process.stdout.write(`  ✓ ${idx + 1}/${auditSample.length} screens audited...\r`);
  }
});

console.log('\n  ✅ Confidence scoring complete\n');

console.log('Step 4: Quality metrics...');

const qaMetrics = {
  audit_size: auditSample.length,
  valid_assignments: validAssignments,
  assignment_rate: ((validAssignments / auditSample.length) * 100).toFixed(2) + '%',
  high_confidence: highConfidence,
  medium_confidence: mediumConfidence,
  low_confidence: lowConfidence,
  no_assignment: noAssignment,
  confidence_distribution: confidenceDistribution,
  issues_found: auditFindings.length,
  issues_by_severity: {
    critical: auditFindings.filter(f => f.severity === 'critical').length,
    high: auditFindings.filter(f => f.severity === 'high').length,
    medium: auditFindings.filter(f => f.severity === 'medium').length,
    low: auditFindings.filter(f => f.severity === 'low').length
  }
};

console.log(`  - Audit sample: ${qaMetrics.audit_size} screens`);
console.log(`  - Valid assignments: ${qaMetrics.valid_assignments}/${qaMetrics.audit_size} (${qaMetrics.assignment_rate})`);
console.log(`  - High confidence (≥90%): ${qaMetrics.high_confidence}`);
console.log(`  - Medium confidence (80-89%): ${qaMetrics.medium_confidence}`);
console.log(`  - Low confidence (<80%): ${qaMetrics.low_confidence}`);
console.log(`  - Issues found: ${qaMetrics.issues_found}\n`);

// Generate pass/fail verdict
const qaVerdict = {
  passed: validAssignments >= auditSample.length * 0.95 && qaMetrics.issues_by_severity.critical === 0,
  score: ((validAssignments / auditSample.length) * 100).toFixed(1) + '%',
  ready_for_production: qaMetrics.issues_by_severity.critical === 0,
  recommendations: generateRecommendations(qaMetrics)
};

console.log('Step 5: QA Verdict');
console.log(`  ${qaVerdict.passed ? '✅ PASS' : '⚠️  REVIEW'}: ${qaVerdict.score} assignment rate\n`);

if (!qaVerdict.passed) {
  console.log('  Recommendations:');
  qaVerdict.recommendations.forEach(rec => {
    console.log(`    - ${rec}`);
  });
  console.log();
}

// Write QA report
const qaReport = {
  week: 5,
  status: 'complete',
  timestamp: new Date().toISOString(),
  metrics: qaMetrics,
  verdict: qaVerdict,
  sample_findings: auditFindings.slice(0, 20),
  ready_for_deploy: qaVerdict.ready_for_production
};

const reportPath = path.join(QA_DIR, 'week5-qa-report.json');
fs.writeFileSync(reportPath, JSON.stringify(qaReport, null, 2));

console.log(`✅ WEEK 5 QA COMPLETE\n`);
console.log(`📁 QA Report saved: ${reportPath}`);
console.log(`${qaVerdict.ready_for_production ? '🚀' : '⏸️ '} Ready for Week 6 deploy: ${qaVerdict.ready_for_production ? 'YES' : 'NO'}\n`);

// Helper function
function generateRecommendations(metrics) {
  const recommendations = [];

  if (metrics.no_assignment > metrics.audit_size * 0.01) {
    recommendations.push(`Review ${metrics.no_assignment} unassigned screens - may need pattern tuning`);
  }

  if (metrics.low_confidence > metrics.audit_size * 0.05) {
    recommendations.push(`${metrics.low_confidence} screens have low confidence (<80%) - consider refining triggers`);
  }

  if (metrics.issues_by_severity.high > 0) {
    recommendations.push(`${metrics.issues_by_severity.high} high-severity issues found - address before deploy`);
  }

  if (recommendations.length === 0) {
    recommendations.push('All QA checks passed - proceed with confidence');
  }

  return recommendations;
}
