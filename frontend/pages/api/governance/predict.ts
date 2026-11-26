/**
 * API Endpoint: POST /api/governance/predict
 * Predict violations 90 days ahead
 */

import type { NextApiRequest, NextApiResponse } from "next";
import { rpcPredictViolations90Days } from "../../../backend/lib/governance-phase1-rpcs";

export default async function handler(
  req: NextApiRequest,
  res: NextApiResponse
) {
  if (req.method !== "POST") {
    return res.status(405).json({ error: "Method not allowed" });
  }

  const { tenantId, companyId } = req.body;

  if (!tenantId || !companyId) {
    return res
      .status(400)
      .json({ error: "Missing tenantId or companyId" });
  }

  try {
    const result = await rpcPredictViolations90Days(tenantId, companyId);
    return res.status(200).json(result);
  } catch (error) {
    return res.status(500).json({ error: String(error) });
  }
}
