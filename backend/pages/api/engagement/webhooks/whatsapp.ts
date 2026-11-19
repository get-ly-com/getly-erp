import { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL || '',
  process.env.SUPABASE_SERVICE_ROLE_KEY || ''
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  // Webhook verification
  if (req.method === 'GET') {
    const mode = req.query['hub.mode'];
    const token = req.query['hub.verify_token'];
    const challenge = req.query['hub.challenge'];

    if (mode === 'subscribe' && token === process.env.WHATSAPP_VERIFY_TOKEN) {
      return res.status(200).send(challenge);
    }

    return res.status(403).json({ error: 'Invalid webhook verification' });
  }

  // Webhook events
  if (req.method === 'POST') {
    try {
      const { entry } = req.body;

      if (!entry) {
        return res.status(400).json({ error: 'No entry in webhook payload' });
      }

      for (const e of entry) {
        const changes = e.changes || [];
        for (const change of changes) {
          if (change.field === 'messages') {
            await handleMessageStatus(change.value);
          }
        }
      }

      return res.status(200).json({ received: true });
    } catch (error) {
      console.error('WhatsApp webhook error:', error);
      return res.status(500).json({ error: 'Internal server error' });
    }
  }

  res.status(405).json({ error: 'Method not allowed' });
}

async function handleMessageStatus(data: any) {
  const statuses = data.statuses || [];
  const messages = data.messages || [];

  // Update message delivery status
  for (const status of statuses) {
    const { id, status: messageStatus, timestamp } = status;

    const statusMap: any = {
      sent: 'sent',
      delivered: 'delivered',
      read: 'read',
      failed: 'failed',
    };

    const mappedStatus = statusMap[messageStatus] || messageStatus;

    await supabase
      .from('engagement.messages')
      .update({
        status: mappedStatus,
        delivery_timestamp: timestamp ? new Date(Number(timestamp) * 1000).toISOString() : null,
      })
      .eq('external_message_id', id);
  }

  // Handle incoming messages (for multi-channel support)
  for (const message of messages) {
    const { id, from, timestamp, text } = message;

    // Could implement inbound message handling here
    console.log('Inbound WhatsApp message:', { id, from, timestamp, text });
  }
}
