#!/usr/bin/env node
/**
 * Seed data for Supply Chain OS Layer 3: Autonomous Supply Chain Capital
 * Financing offers (100 scenarios) + Payment terms + Working capital limits
 */

import { createClient } from '@supabase/supabase-js';

const supabase = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SERVICE_KEY);

async function generateFinancingOffers() {
  const offers = [];

  for (let i = 0; i < 100; i++) {
    const loanAmount = Math.floor(Math.random() * 1000000) + 50000;
    const tenor = [30, 60, 90][Math.floor(Math.random() * 3)];
    const baseRate = 2.5;
    const riskPremium = Math.random() * 3;
    const interestRate = baseRate + riskPremium;

    offers.push({
      offer_id: `FIN-${String(i + 1).padStart(4, '0')}`,
      loan_amount: loanAmount,
      tenor_days: tenor,
      interest_rate: parseFloat(interestRate.toFixed(2)),
      monthly_payment: (loanAmount / (tenor / 30) * (1 + interestRate / 100)).toFixed(2),
      collateral_type: ['invoice', 'inventory', 'ar'][Math.floor(Math.random() * 3)],
      max_ltv: (Math.random() * 20 + 60).toFixed(1),
      approval_probability: (Math.random() * 25 + 70).toFixed(1),
      is_active: true,
      created_at: new Date().toISOString(),
    });
  }

  const { error } = await supabase.from('capital.financing_offers').insert(offers);
  if (error) throw error;
  console.log(`✓ Created 100 financing offer scenarios`);
}

async function generatePaymentTerms() {
  const terms = [
    { name: 'Pay on Delivery', days: 0, discount: 0, description: 'Pay when goods arrive' },
    { name: 'Net 7', days: 7, discount: 0.02, description: '2% discount for 7-day payment' },
    { name: 'Net 30', days: 30, discount: 0, description: 'Standard 30-day terms' },
    { name: 'Net 60', days: 60, discount: -0.01, description: '1% upcharge for 60 days' },
    { name: 'Net 90', days: 90, discount: -0.02, description: '2% upcharge for 90 days' },
  ];

  const paymentTermData = [];
  for (let i = 0; i < 20; i++) {
    for (const term of terms) {
      paymentTermData.push({
        company_size: ['micro', 'small', 'medium', 'large'][i % 4],
        term_name: term.name,
        payment_days: term.days,
        discount_percentage: term.discount,
        description: term.description,
        is_recommended: i % 5 === 0,
        created_at: new Date().toISOString(),
      });
    }
  }

  const { error } = await supabase.from('capital.payment_terms').insert(paymentTermData);
  if (error) throw error;
  console.log(`✓ Created payment term options (5 terms x 20 company profiles)`);
}

async function generateWorkingCapitalLimits() {
  const limits = [];
  const companySizes = [
    { size: 'micro', minRevenue: 100000, maxRevenue: 1000000, creditLimit: 50000 },
    { size: 'small', minRevenue: 1000000, maxRevenue: 10000000, creditLimit: 500000 },
    { size: 'medium', minRevenue: 10000000, maxRevenue: 100000000, creditLimit: 5000000 },
    { size: 'large', minRevenue: 100000000, maxRevenue: 1000000000, creditLimit: 50000000 },
  ];

  for (const size of companySizes) {
    for (let i = 0; i < 25; i++) {
      const revenue = Math.floor(Math.random() * (size.maxRevenue - size.minRevenue)) + size.minRevenue;
      const creditLimit = Math.floor(revenue * 0.15); // 15% of annual revenue

      limits.push({
        company_size: size.size,
        annual_revenue: revenue,
        recommended_credit_limit: creditLimit,
        max_credit_limit: creditLimit * 1.5,
        utilization_rate: (Math.random() * 60).toFixed(1),
        default_risk_score: (Math.random() * 100).toFixed(1),
        created_at: new Date().toISOString(),
      });
    }
  }

  const { error } = await supabase.from('capital.working_capital_limits').insert(limits);
  if (error) throw error;
  console.log(`✓ Created working capital limits (100 company profiles)`);
}

async function generateSupplierPaymentSchedules() {
  const schedules = [];

  for (let i = 0; i < 50; i++) {
    const totalAmount = Math.floor(Math.random() * 500000) + 10000;
    const paymentDays = [30, 60, 90][Math.floor(Math.random() * 3)];

    // Split into installments
    const numInstallments = paymentDays === 30 ? 1 : paymentDays === 60 ? 2 : 3;

    for (let inst = 0; inst < numInstallments; inst++) {
      schedules.push({
        schedule_id: `SCHED-${String(i + 1).padStart(4, '0')}-${inst + 1}`,
        total_amount: totalAmount,
        installment_amount: (totalAmount / numInstallments).toFixed(2),
        installment_number: inst + 1,
        due_date: new Date(Date.now() + (paymentDays / numInstallments * (inst + 1) * 86400000)).toISOString(),
        status: 'pending',
        created_at: new Date().toISOString(),
      });
    }
  }

  const { error } = await supabase.from('capital.supplier_payment_schedules').insert(schedules);
  if (error) throw error;
  console.log(`✓ Created supplier payment schedules (150+ payment installments)`);
}

async function main() {
  try {
    console.log('Seeding Supply Chain OS Layer 3 (Capital)...\n');
    await generateFinancingOffers();
    await generatePaymentTerms();
    await generateWorkingCapitalLimits();
    await generateSupplierPaymentSchedules();
    console.log('\n✓ Layer 3 seed complete');
  } catch (error) {
    console.error('Seed error:', error.message);
    process.exit(1);
  }
}

main();
