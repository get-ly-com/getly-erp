/**
 * API Endpoint: POST /api/governance/generate-token
 * Generate cryptographic compliance token
 */

import type { NextApiRequest, NextApiResponse } from "next";
import { rpcGenerateComplianceToken } from "../../../backend/lib/governance-phase1-rpcs";

export default async function handler(
  req: NextApiRequest,
  res: NextApiResponse
) {
  if (req.method !== "POST") {
    return res.status(405).json({ error: "Method not allowed" });
  }

  const { tenantId, evidenceType, controlId, evidenceData } = req.body;

  if (!tenantId || !evidenceType || !controlId) {
    return res.status(400).json({ error: "Missing required fields" });
  }

  try {
    const result = await rpcGenerateComplianceToken(
      tenantId,
      evidenceType,
      controlId,
      evidenceData || {}
    );
    return res.status(200).json(result);
  } catch (error) {
    return res.status(500).json({ error: String(error) });
  }
}
