import type { NextApiRequest, NextApiResponse } from 'next';
import { TEST_SERVICES, TEST_TRACKING, type TestService, testLabelPdf, testLabelZpl } from '@/lib/carriers/testCourier';

// GET /api/inventory/courier-label?n=TEST000000000000&s=standard[&f=zpl]
// The built-in test courier's label. It carries only the test tracking number and service (no names or
// addresses), so it needs no sign-in. Real couriers host their own labels.

export default function handler(req: NextApiRequest, res: NextApiResponse) {
  if (req.method !== 'GET') { res.setHeader('Allow', 'GET'); return res.status(405).json({ error: 'Use GET' }); }
  const tracking = String(req.query.n || '');
  const service = String(req.query.s || '') as TestService;
  if (!TEST_TRACKING.test(tracking) || !(service in TEST_SERVICES)) return res.status(404).json({ error: 'Label not found' });
  const name = TEST_SERVICES[service].name;
  res.setHeader('Cache-Control', 'private, max-age=3600');
  if (req.query.f === 'zpl') {
    res.setHeader('Content-Type', 'text/plain; charset=utf-8');
    res.setHeader('Content-Disposition', `inline; filename="${tracking}.zpl"`);
    return res.status(200).send(testLabelZpl(tracking, name));
  }
  res.setHeader('Content-Type', 'application/pdf');
  res.setHeader('Content-Disposition', `inline; filename="${tracking}.pdf"`);
  return res.status(200).send(testLabelPdf(['TEST LABEL', 'Not for shipping', `Test courier, ${name}`, `Tracking ${tracking}`, 'Made by Get-ly test mode']));
}
