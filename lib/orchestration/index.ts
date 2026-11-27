// Core Orchestration Layer Exports
export * from './genesis-orchestrator';
export * from './board-orchestrator';
export * from './equity-orchestrator';
export * from './commerce-orchestrator';
export * from './vc-orchestrator';
export * from './payroll-orchestrator';
export * from './governance-orchestrator';
export * from './settlement-orchestrator';
export * from './zones-orchestrator';
export * from './ip-orchestrator';

import {
  createCompanyGenesis,
  executeAIBoardDecision,
  checkSpawnThresholds,
  spawnNewCompany,
  findTransactionOpportunities,
  initiateNegotiation,
  scoreCompanies,
  processPayroll,
  detectFraud,
  monitorPaymentNeeds,
  createZone,
  generateInvention,
} from './index';

// Master orchestration type
export interface OrchestratorSystem {
  genesis: typeof createCompanyGenesis;
  board: typeof executeAIBoardDecision;
  equity: typeof checkSpawnThresholds;
  commerce: typeof findTransactionOpportunities;
  vc: typeof scoreCompanies;
  payroll: typeof processPayroll;
  governance: typeof detectFraud;
  settlement: typeof monitorPaymentNeeds;
  zones: typeof createZone;
  ip: typeof generateInvention;
}

// System initialization
export async function initializeAutonomousSystem(tenantId: string) {
  return {
    tenantId,
    status: 'initialized',
    orchestrators: {
      genesis: 'ready',
      board: 'ready',
      equity: 'ready',
      commerce: 'ready',
      vc: 'ready',
      payroll: 'ready',
      governance: 'ready',
      settlement: 'ready',
      zones: 'ready',
      ip: 'ready',
    },
  };
}
