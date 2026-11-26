/**
 * API Endpoint: POST /api/governance/verify-transaction
 * Real-time transaction compliance verification
 */

import type { NextApiRequest, NextApiResponse } from "next";
import { rpcCheckTransactionCompliance } from "../../../backend/lib/governance-phase1-rpcs";

export default async function handler(
  req: NextApiRequest,
  res: NextApiResponse
) {
  if (req.method !== "POST") {
    return res.status(405).json({ error: "Method not allowed" });
  }

  const { tenantId, transactionId, type, amount, currency } = req.body;

  if (!tenantId || !transactionId || !type || !amount) {
    return res.status(400).json({ error: "Missing required fields" });
  }

  try {
    const result = await rpcCheckTransactionCompliance(
      tenantId,
      transactionId,
      type,
      amount,
      currency || "USD"
    );
    return res.status(200).json(result);
  } catch (error) {
    return res.status(500).json({ error: String(error) });
  }
}
