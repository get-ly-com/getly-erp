import type { NextApiRequest, NextApiResponse } from 'next';

// PayTR posts every payment result here and needs a plain "OK" back, or it keeps retrying and
// flags the merchant. We don't act on this message: the invoice is only marked paid after our
// server asks PayTR itself (durum-sorgu) whether that payment went through. Companies set this
// URL as the notification URL in their PayTR panel.
export default function handler(req: NextApiRequest, res: NextApiResponse) {
  res.setHeader('Content-Type', 'text/plain');
  res.status(200).send('OK');
}
