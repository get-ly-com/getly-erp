import { createServerSupabaseClient } from '@supabase/auth-helpers-nextjs';
import { NextApiRequest, NextApiResponse } from 'next';

const getSupabase = (req: NextApiRequest, res: NextApiResponse) =>
  createServerSupabaseClient({ req, res });

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const supabase = getSupabase(req, res);
    const { id } = req.query;

    // Get authenticated user
    const { data: { session } } = await supabase.auth.getSession();
    if (!session?.user) return res.status(401).json({ error: 'Unauthorized' });

    // Get user's company
    const { data: userRole } = await supabase
      .from('user_roles')
      .select('company_id')
      .eq('user_id', session.user.id)
      .eq('is_active', true)
      .limit(1)
      .single();

    if (!userRole?.company_id) return res.status(403).json({ error: 'No active company' });

    if (req.method === 'PUT') {
      // Update payment term
      const { term_code, description, net_days, discount_percent, discount_days, notes, is_active } = req.body;

      // Verify ownership
      const { data: existing } = await supabase
        .from('payment_terms')
        .select('id')
        .eq('id', id)
        .eq('company_id', userRole.company_id)
        .single();

      if (!existing) return res.status(404).json({ error: 'Payment term not found' });

      const { data, error } = await supabase
        .from('payment_terms')
        .update({
          term_code,
          description,
          net_days,
          discount_percent: discount_percent || null,
          discount_days: discount_days || null,
          notes: notes || null,
          is_active: is_active !== false,
          updated_at: new Date().toISOString()
        })
        .eq('id', id)
        .select()
        .single();

      if (error) throw error;
      return res.status(200).json(data);
    }

    if (req.method === 'DELETE') {
      // Delete payment term (soft delete by marking inactive)
      const { data: existing } = await supabase
        .from('payment_terms')
        .select('id')
        .eq('id', id)
        .eq('company_id', userRole.company_id)
        .single();

      if (!existing) return res.status(404).json({ error: 'Payment term not found' });

      const { data, error } = await supabase
        .from('payment_terms')
        .update({
          is_active: false,
          updated_at: new Date().toISOString()
        })
        .eq('id', id)
        .select()
        .single();

      if (error) throw error;
      return res.status(200).json(data);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Payment term error:', error);
    return res.status(500).json({ error: error.message });
  }
}
