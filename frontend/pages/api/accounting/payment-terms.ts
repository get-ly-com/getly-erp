import { createServerSupabaseClient } from '@supabase/auth-helpers-nextjs';
import { NextApiRequest, NextApiResponse } from 'next';

const getSupabase = (req: NextApiRequest, res: NextApiResponse) =>
  createServerSupabaseClient({ req, res });

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  try {
    const supabase = getSupabase(req, res);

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

    if (req.method === 'GET') {
      // Get all payment terms for the company
      const { data, error } = await supabase
        .from('payment_terms')
        .select('*')
        .eq('company_id', userRole.company_id)
        .order('is_active', { ascending: false })
        .order('term_code', { ascending: true });

      if (error) throw error;
      return res.status(200).json(data);
    }

    if (req.method === 'POST') {
      // Create new payment term
      const { term_code, description, net_days, discount_percent, discount_days, notes } = req.body;

      const { data, error } = await supabase
        .from('payment_terms')
        .insert([{
          company_id: userRole.company_id,
          term_code,
          description,
          net_days,
          discount_percent: discount_percent || null,
          discount_days: discount_days || null,
          notes: notes || null,
          is_active: true
        }])
        .select()
        .single();

      if (error) throw error;
      return res.status(201).json(data);
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (error: any) {
    console.error('Payment terms error:', error);
    return res.status(500).json({ error: error.message });
  }
}
