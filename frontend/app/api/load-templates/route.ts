/**
 * API endpoint to load written templates directly into the database
 * POST /api/load-templates
 *
 * This executes core.load_written_templates() for all verified trades.
 */

import { createClient } from '@supabase/supabase-js';
import { NextRequest, NextResponse } from 'next/server';
import fs from 'fs/promises';
import path from 'path';

// Initialize Supabase client with service role for backend access
const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL!;
const supabaseKey = process.env.SUPABASE_SERVICE_ROLE_KEY || process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!;

const supabase = createClient(supabaseUrl, supabaseKey);

interface LoadResult {
  code: string;
  count: number;
  success: boolean;
  error?: string;
}

async function parseSQLFile() {
  const sqlPath = path.join(
    process.cwd(),
    '..',
    'scripts',
    'trade-templates-written',
    'load_all_trades.sql'
  );

  try {
    const content = await fs.readFile(sqlPath, 'utf-8');
    const trades: Array<{ code: string; count: number; sql: string }> = [];
    const lines = content.split('\n');

    for (let i = 0; i < lines.length; i++) {
      const line = lines[i].trim();
      const commentMatch = line.match(/^-- ([^\s]+) \((\d+) templates\)$/);

      if (commentMatch) {
        const code = commentMatch[1];
        const count = parseInt(commentMatch[2]);

        let j = i + 1;
        while (j < lines.length && !lines[j].trim().startsWith('SELECT')) {
          j++;
        }

        if (j < lines.length) {
          let sqlLines = [];
          while (j < lines.length) {
            sqlLines.push(lines[j]);
            if (lines[j].includes(';')) break;
            j++;
          }

          const sql = sqlLines.join('\n').trim();
          if (sql) {
            trades.push({ code, count, sql });
          }
        }
      }
    }

    return trades;
  } catch (err) {
    console.error('Failed to parse SQL file:', err);
    return [];
  }
}

export async function POST(request: NextRequest) {
  try {
    // Parse request body for optional parameters
    const body = await request.json().catch(() => ({}));
    const { limit = null, startIndex = 0 } = body;

    // Get trades to load
    const trades = await parseSQLFile();

    if (trades.length === 0) {
      return NextResponse.json(
        { error: 'No trades found in SQL file' },
        { status: 400 }
      );
    }

    // Apply limit if specified
    const tradesToLoad = limit ? trades.slice(startIndex, startIndex + limit) : trades;

    console.log(`Loading ${tradesToLoad.length} templates from ${startIndex}...`);

    const results: LoadResult[] = [];

    for (const trade of tradesToLoad) {
      try {
        // Execute the SQL directly
        const { data, error } = await supabase.rpc('load_written_templates', {
          p_code: trade.code,
          p_json: await loadTradeJSON(trade.code)
        });

        if (error) {
          console.error(`Failed to load ${trade.code}:`, error);
          results.push({
            code: trade.code,
            count: trade.count,
            success: false,
            error: error.message
          });
        } else {
          console.log(`Loaded ${trade.code}: ${trade.count} templates`);
          results.push({
            code: trade.code,
            count: trade.count,
            success: true
          });
        }
      } catch (err: any) {
        console.error(`Exception loading ${trade.code}:`, err);
        results.push({
          code: trade.code,
          count: trade.count,
          success: false,
          error: err.message
        });
      }
    }

    // Calculate statistics
    const successful = results.filter(r => r.success);
    const failed = results.filter(r => !r.success);
    const totalLoaded = successful.reduce((sum, r) => sum + r.count, 0);

    return NextResponse.json({
      success: failed.length === 0,
      loaded: successful.length,
      failed: failed.length,
      totalTemplates: totalLoaded,
      results,
      summary: {
        total: results.length,
        successful: successful.length,
        failed: failed.length,
        templatesLoaded: totalLoaded
      }
    });
  } catch (err: any) {
    console.error('API error:', err);
    return NextResponse.json(
      { error: err.message },
      { status: 500 }
    );
  }
}

async function loadTradeJSON(code: string): Promise<any[]> {
  try {
    const jsonPath = path.join(
      process.cwd(),
      '..',
      'scripts',
      'trade-templates-written',
      'out',
      `${code}.json`
    );
    const content = await fs.readFile(jsonPath, 'utf-8');
    return JSON.parse(content);
  } catch (err) {
    console.error(`Failed to load JSON for ${code}:`, err);
    return [];
  }
}
