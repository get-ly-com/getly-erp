import type { NextApiRequest, NextApiResponse } from 'next';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.SUPABASE_SERVICE_ROLE_KEY!
);

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const { method } = req;
    const tenantId = req.headers['x-tenant-id'] as string;
    const userId = req.headers['x-user-id'] as string;

    if (!tenantId || !userId) {
      return res.status(401).json({ error: 'Unauthorized' });
    }

    if (method === 'GET') {
      const { days = '7' } = req.query;
      const daysNum = parseInt(days as string);
      const startDate = new Date();
      startDate.setDate(startDate.getDate() - daysNum);

      const { data: analytics, error } = await supabase
        .from('discuss.chat_analytics')
        .select('*')
        .eq('tenant_id', tenantId)
        .gte('metric_date', startDate.toISOString().split('T')[0])
        .order('metric_date', { ascending: true });

      if (error) throw error;

      // Calculate totals
      const totals = analytics.reduce(
        (acc, day) => ({
          total_messages: acc.total_messages + (day.total_messages || 0),
          total_users: Math.max(acc.total_users, day.total_users || 0),
          active_channels: Math.max(acc.active_channels, day.active_channels || 0),
          total_reactions: acc.total_reactions + (day.reaction_count || 0),
          total_threads: acc.total_threads + (day.thread_count || 0),
        }),
        {
          total_messages: 0,
          total_users: 0,
          active_channels: 0,
          total_reactions: 0,
          total_threads: 0,
        }
      );

      return res.status(200).json({
        daily: analytics,
        totals,
        period_days: daysNum,
      });
    }

    if (method === 'POST') {
      // This would be called by a cron job to compute daily analytics
      const today = new Date().toISOString().split('T')[0];

      // Count messages
      const { count: messageCount } = await supabase
        .from('discuss.messages')
        .select('*', { count: 'exact', head: true })
        .eq('tenant_id', tenantId)
        .gte('created_at', `${today}T00:00:00Z`)
        .lt('created_at', `${today}T23:59:59Z`);

      // Count active users
      const { count: userCount } = await supabase
        .from('discuss.messages')
        .select('user_id', { count: 'exact', head: true })
        .eq('tenant_id', tenantId)
        .gte('created_at', `${today}T00:00:00Z`)
        .lt('created_at', `${today}T23:59:59Z`);

      // Count active channels
      const { count: channelCount } = await supabase
        .from('discuss.messages')
        .select('channel_id', { count: 'exact', head: true })
        .eq('tenant_id', tenantId)
        .gte('created_at', `${today}T00:00:00Z`)
        .lt('created_at', `${today}T23:59:59Z`);

      // Upsert analytics
      const { data: analyticsRecord, error } = await supabase
        .from('discuss.chat_analytics')
        .upsert(
          {
            tenant_id: tenantId,
            metric_date: today,
            total_messages: messageCount || 0,
            total_users: userCount || 0,
            active_channels: channelCount || 0,
          },
          { onConflict: 'tenant_id,metric_date' }
        )
        .select()
        .single();

      if (error) throw error;

      return res.status(201).json(analyticsRecord);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Analytics API error:', error);
    return res.status(500).json({ error: error.message });
  }
}
