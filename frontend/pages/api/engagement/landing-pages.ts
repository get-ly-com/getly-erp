import { ENGAGEMENT_API_LIVE, engagementNotReady } from '@/lib/engagement';
import type { NextApiRequest, NextApiResponse } from 'next';
import { supabase } from '@/lib/supabase';
import { getCurrentTenant } from '@/lib/auth';

// Only these columns can be changed by PATCH (never tenant_id, id or created_at)
const EDITABLE = ['name', 'slug', 'title', 'description', 'layout_type', 'form_id', 'sections'];
const editable = (body: any) => Object.fromEntries(EDITABLE.filter((k) => body && body[k] !== undefined).map((k) => [k, body[k]]));

export default async function handler(req: NextApiRequest, res: NextApiResponse) {
  if (!ENGAGEMENT_API_LIVE) return engagementNotReady(res);
  try {
    const tenant = await getCurrentTenant(req);
    if (!tenant) return res.status(401).json({ error: 'Unauthorized' });

    if (req.method === 'GET') {
      const { id } = req.query;

      if (id) {
        const { data, error } = await supabase
          .from('landing_pages')
          .select('*')
          .eq('id', id)
          .eq('tenant_id', tenant.id)
          .single();

        if (error) return res.status(404).json({ error: error.message });
        return res.status(200).json(data);
      }

      const { data, error } = await supabase
        .from('landing_pages')
        .select('*')
        .eq('tenant_id', tenant.id)
        .order('created_at', { ascending: false });

      if (error) return res.status(500).json({ error: error.message });
      return res.status(200).json(data);
    }

    if (req.method === 'POST') {
      const { name, slug, title, description, layout_type, form_id } = req.body;

      if (!name || !slug) {
        return res.status(400).json({ error: 'Name and slug are required' });
      }

      const { data: existing } = await supabase
        .from('landing_pages')
        .select('id')
        .eq('tenant_id', tenant.id)
        .eq('slug', slug)
        .single();

      if (existing) {
        return res.status(409).json({ error: 'Slug already exists' });
      }

      const { data, error } = await supabase
        .from('landing_pages')
        .insert([{
          tenant_id: tenant.id,
          name,
          slug,
          title: title || name,
          description,
          layout_type: layout_type || 'hero-form',
          form_id,
          sections: [],
          created_by: tenant.user_id,
        }])
        .select()
        .single();

      if (error) return res.status(500).json({ error: error.message });
      return res.status(201).json(data);
    }

    if (req.method === 'PATCH') {
      const { id } = req.query;
      if (!id) return res.status(400).json({ error: 'ID required' });

      const { data: landing_page } = await supabase
        .from('landing_pages')
        .select('id')
        .eq('id', id)
        .eq('tenant_id', tenant.id)
        .single();

      if (!landing_page) {
        return res.status(404).json({ error: 'Not found' });
      }

      const { data, error } = await supabase
        .from('landing_pages')
        .update({ ...editable(req.body), updated_at: new Date().toISOString() })
        .eq('id', id)
        .eq('tenant_id', tenant.id)
        .select()
        .single();

      if (error) return res.status(500).json({ error: error.message });
      return res.status(200).json(data);
    }

    if (req.method === 'DELETE') {
      const { id } = req.query;
      if (!id) return res.status(400).json({ error: 'ID required' });

      const { data: landing_page } = await supabase
        .from('landing_pages')
        .select('id')
        .eq('id', id)
        .eq('tenant_id', tenant.id)
        .single();

      if (!landing_page) {
        return res.status(404).json({ error: 'Not found' });
      }

      const { error } = await supabase
        .from('landing_pages')
        .delete()
        .eq('id', id);

      if (error) return res.status(500).json({ error: error.message });
      return res.status(200).json({ success: true });
    }

    return res.status(405).json({ error: 'Method not allowed' });
  } catch (err) {
    return res.status(500).json({ error: 'Internal server error' });
  }
}
