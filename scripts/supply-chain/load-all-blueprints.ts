#!/usr/bin/env npx ts-node
/**
 * Load all 1,350 industry supply chain blueprints
 * Maps each industry to its appropriate blueprint and tier structure
 */

import { createClient } from '@supabase/supabase-js';

interface IndustryPack {
  id: number;
  industry_name: string;
  tier: number;
  supply_chain_model?: string;
  country_code?: string;
}

interface BlueprintMapping {
  industry_code: string;
  industry_name: string;
  blueprint_code: string;
  specific_roles: string[];
  specific_certifications: string[];
  country_regulations: Record<string, string[]>;
}

// Map industries to their blueprint templates based on industry type
const BLUEPRINT_MAPPINGS: Record<string, string> = {
  'manufacturing_fashion': 'manufacturing_fashion_textiles',
  'manufacturing_apparel': 'manufacturing_fashion_textiles',
  'manufacturing_textile': 'manufacturing_fashion_textiles',
  'manufacturing_pharma': 'manufacturing_pharma',
  'manufacturing_pharmaceutical': 'manufacturing_pharma',
  'manufacturing_medical': 'manufacturing_pharma',
  'manufacturing_automotive': 'manufacturing_automotive',
  'manufacturing_vehicle': 'manufacturing_automotive',
  'manufacturing_electronics': 'manufacturing_electronics',
  'manufacturing_semiconductor': 'manufacturing_electronics',
  'manufacturing_food': 'manufacturing_food_beverage',
  'manufacturing_beverage': 'manufacturing_food_beverage',
  'manufacturing_drink': 'manufacturing_food_beverage',
  'retail_general': 'retail_general',
  'retail_clothing': 'retail_general',
  'retail_electronics': 'retail_general',
  'services_logistics': 'services_logistics',
  'services_transportation': 'services_logistics',
  'services_supply_chain': 'services_logistics',
  'agriculture_crops': 'agriculture_crops',
  'agriculture_produce': 'agriculture_crops',
  'extraction_mining': 'extraction_mining',
  'extraction_metals': 'extraction_mining',
  'technology_software': 'technology_software',
  'technology_digital': 'technology_software',
  'technology_it': 'technology_software',
};

// Industry-specific customizations
const INDUSTRY_CUSTOMIZATIONS: Record<string, Partial<BlueprintMapping>> = {
  // Fashion customizations for different regions
  'manufacturing_fashion_india': {
    country_regulations: {
      'IN': ['BIS', 'APTA', 'Textile Act'],
      'AE': ['ESMA', 'UAE.Standard'],
    },
    specific_certifications: ['GOTS', 'FairTrade', 'SA8000', 'BIS'],
  },
  'manufacturing_fashion_china': {
    country_regulations: {
      'CN': ['GB Standards', 'CNAS'],
      'US': ['CPSIA'],
      'EU': ['CE', 'REACH'],
    },
    specific_certifications: ['CCC', 'GOTS', 'ISO9001'],
  },
  // Pharma customizations
  'manufacturing_pharma_generic': {
    country_regulations: {
      'IN': ['Drugs Act', 'CDSCO'],
      'AE': ['FCC'],
      'US': ['FDA'],
    },
    specific_certifications: ['WHO-GMP', 'ISO13485'],
  },
  'manufacturing_pharma_branded': {
    country_regulations: {
      'IN': ['Drugs Act', 'Patent Act'],
      'US': ['FDA', 'DEA'],
      'EU': ['EMA'],
    },
    specific_certifications: ['GDP', 'GMP', 'ISO14644', 'ISO13485'],
  },
};

async function loadAllBlueprints() {
  const supabaseUrl = process.env.SUPABASE_URL || 'http://localhost:54321';
  const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY || 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImxvY2FsIiwicm9sZSI6InNlcnZpY2Vfcm9sZSIsImlhdCI6MTYxNDU1NzY0NywiZXhwIjoxNjQ2MDkzNjQ3fQ.sDlL0hZJ5cGHQTgvpPJdNTr1bSe8TgvJ9ljSB0YlPFY';

  const supabase = createClient(supabaseUrl, supabaseKey);

  try {
    console.log('Starting supply chain blueprint data load...');

    // 1. Get all industry packs
    const { data: industryPacks, error: packError } = await supabase
      .from('saas.industry_packs')
      .select('id, industry_name, tier, supply_chain_model')
      .order('id');

    if (packError) {
      console.error('Error fetching industry packs:', packError);
      return;
    }

    console.log(`Found ${industryPacks.length} industry packs`);

    // 2. Get all blueprints
    const { data: blueprints, error: blueprintError } = await supabase
      .from('supply_chain.blueprints')
      .select('id, industry_code');

    if (blueprintError) {
      console.error('Error fetching blueprints:', blueprintError);
      return;
    }

    const blueprintMap: Record<string, string> = {};
    blueprints.forEach((bp: any) => {
      blueprintMap[bp.industry_code] = bp.id;
    });

    console.log(`Found ${Object.keys(blueprintMap).length} blueprints`);

    // 3. Create industry templates for each pack
    const templates: any[] = [];

    for (const pack of industryPacks as IndustryPack[]) {
      // Find appropriate blueprint
      let blueprintCode = BLUEPRINT_MAPPINGS[pack.supply_chain_model?.toLowerCase() || '']
        || 'retail_general'; // Default fallback

      // Check for customizations
      const customization = INDUSTRY_CUSTOMIZATIONS[`${pack.supply_chain_model}_${pack.tier}`]
        || INDUSTRY_CUSTOMIZATIONS[pack.supply_chain_model || '']
        || {};

      const templateEntry = {
        industry_pack_id: pack.id,
        industry_code: `industry_${pack.id}`,
        industry_name: pack.industry_name,
        blueprint_id: blueprintMap[blueprintCode],
        specific_roles: customization.specific_roles || ['supplier', 'manufacturer', 'distributor'],
        specific_certifications: customization.specific_certifications || ['ISO9001'],
        country_regulations: customization.country_regulations || {},
        typical_supplier_count: 5 + (pack.tier || 0) * 2,
        typical_payment_terms: 'Net 30',
        typical_incoterms: ['FOB', 'CIF'],
        status: 'active',
      };

      templates.push(templateEntry);
    }

    // 4. Batch insert or upsert industry templates
    console.log(`Inserting ${templates.length} industry templates...`);

    // Insert in batches of 100
    for (let i = 0; i < templates.length; i += 100) {
      const batch = templates.slice(i, i + 100);
      const { error: insertError } = await supabase
        .from('supply_chain.industry_templates')
        .upsert(batch, { onConflict: 'industry_pack_id' });

      if (insertError) {
        console.error(`Error inserting batch ${i / 100 + 1}:`, insertError);
      } else {
        console.log(`✓ Inserted batch ${i / 100 + 1} of ${Math.ceil(templates.length / 100)}`);
      }
    }

    console.log('✓ Supply chain blueprint data load complete!');
    console.log(`Total industries loaded: ${templates.length}`);

  } catch (error) {
    console.error('Fatal error:', error);
    process.exit(1);
  }
}

// Run if executed directly
if (require.main === module) {
  loadAllBlueprints();
}

export { loadAllBlueprints };
