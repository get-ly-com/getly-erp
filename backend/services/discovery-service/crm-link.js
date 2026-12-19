/**
 * DISCOVERY → CRM LINK
 *
 * Sends discovered prospects to CRM as contacts
 * Maps discovery.prospects → crm.contacts
 */

const { createClient } = require('@supabase/supabase-js');

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SERVICE_ROLE_KEY
);

/**
 * Send prospect to CRM
 * Creates a new CRM contact from a discovery prospect
 */
async function sendProspectToCRM(prospectId, tenantId) {
  try {
    console.log(`\n📧 Sending prospect ${prospectId} to CRM...`);

    // Step 1: Fetch the prospect from discovery
    const { data: prospect, error: fetchError } = await supabase
      .from('discovery.prospects')
      .select('*')
      .eq('id', prospectId)
      .single();

    if (fetchError) {
      console.error(`Error fetching prospect: ${fetchError.message}`);
      return { success: false, error: 'Prospect not found' };
    }

    if (!prospect) {
      return { success: false, error: 'Prospect not found' };
    }

    console.log(`Found prospect: ${prospect.company_name}`);

    // Step 2: Create a CRM contact from the prospect
    const crmContact = {
      tenant_id: tenantId,
      name: prospect.founder_name || prospect.company_name,
      email: prospect.email || prospect.company_email,
      phone: prospect.phone,
      company_name: prospect.company_name,
      website: prospect.website,
      industry: prospect.industry,
      country: prospect.country,

      // Link back to discovery source for tracking
      source: 'discovery',
      discovery_prospect_id: prospectId,
      discovery_source: prospect.registration_source,

      // Score & metadata
      score: prospect.score || 75,
      metadata: {
        discovery_id: prospectId,
        founder_name: prospect.founder_name,
        city: prospect.city,
        discovery_date: new Date().toISOString(),
        quality_score: prospect.score
      },

      // Status: new lead
      status: 'lead',
      stage: 'prospect',

      created_at: new Date().toISOString(),
      updated_at: new Date().toISOString()
    };

    // Step 3: Insert into CRM contacts table
    const { data: crmData, error: crmError } = await supabase
      .from('crm.contacts')
      .insert([crmContact])
      .select('id')
      .single();

    if (crmError) {
      // If contact already exists (duplicate email), that's OK
      if (crmError.message.includes('duplicate') || crmError.message.includes('unique')) {
        console.log(`⚠️  Contact already in CRM (duplicate email): ${prospect.email}`);

        // Try to find and link existing contact
        const { data: existing } = await supabase
          .from('crm.contacts')
          .select('id')
          .eq('email', prospect.email)
          .eq('tenant_id', tenantId)
          .single();

        if (existing) {
          // Update the contact with discovery link
          await supabase
            .from('crm.contacts')
            .update({
              discovery_prospect_id: prospectId,
              metadata: { ...crmContact.metadata, linked_at: new Date().toISOString() }
            })
            .eq('id', existing.id);

          return {
            success: true,
            message: 'Contact already in CRM, linked discovery prospect',
            contact_id: existing.id,
            duplicate: true
          };
        }
      } else {
        console.error(`Error creating CRM contact: ${crmError.message}`);
        return { success: false, error: crmError.message };
      }
    }

    // Step 4: Mark prospect as sent to CRM in discovery
    if (crmData?.id) {
      await supabase
        .from('discovery.prospects')
        .update({
          status: 'sent_to_crm',
          crm_contact_id: crmData.id,
          sent_to_crm_at: new Date().toISOString()
        })
        .eq('id', prospectId);
    }

    console.log(`✅ Prospect sent to CRM!`);
    console.log(`   Company: ${prospect.company_name}`);
    console.log(`   Email: ${prospect.email}`);
    console.log(`   Contact ID: ${crmData?.id}`);

    return {
      success: true,
      contact_id: crmData?.id,
      company_name: prospect.company_name,
      email: prospect.email
    };

  } catch (error) {
    console.error(`Failed to send prospect to CRM: ${error.message}`);
    return { success: false, error: error.message };
  }
}

/**
 * Bulk send multiple prospects to CRM
 */
async function sendProspectsToCRM(prospectIds, tenantId) {
  console.log(`\n📧 Bulk sending ${prospectIds.length} prospects to CRM...`);

  const results = {
    success: 0,
    failed: 0,
    duplicates: 0,
    details: []
  };

  for (const prospectId of prospectIds) {
    const result = await sendProspectToCRM(prospectId, tenantId);
    results.details.push(result);

    if (result.success) {
      if (result.duplicate) {
        results.duplicates++;
      } else {
        results.success++;
      }
    } else {
      results.failed++;
    }
  }

  console.log(`\n📊 Bulk send complete:`);
  console.log(`   ✅ Sent: ${results.success}`);
  console.log(`   ⚠️  Duplicates (linked): ${results.duplicates}`);
  console.log(`   ❌ Failed: ${results.failed}`);

  return results;
}

module.exports = {
  sendProspectToCRM,
  sendProspectsToCRM
};
