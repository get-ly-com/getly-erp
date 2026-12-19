/**
 * NEW REGISTRATIONS DASHBOARD
 *
 * Real-time monitoring of new company registrations
 * - Detections by country/industry
 * - Email performance metrics
 * - Conversion funnel
 * - Revenue impact
 */

import React, { useState, useEffect } from 'react';
import { Card, Metric, Text, LineChart, BarChart, Grid, Badge, Button, Flex } from '@tremor/react';
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.NEXT_PUBLIC_SUPABASE_URL!,
  process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!
);

interface DashboardMetrics {
  total_registrations: number;
  emails_sent: number;
  emails_opened: number;
  emails_replied: number;
  converted_to_trial: number;
  converted_to_paid: number;
  open_rate: number;
  reply_rate: number;
  trial_conversion_rate: number;
  mrr_generated: number;
}

interface CountryMetrics {
  country_code: string;
  country: string;
  total_registrations: number;
  emails_sent: number;
  conversions: number;
  mrr_generated: number;
  open_rate: number;
}

interface IndustryMetrics {
  industry: string;
  total_registrations: number;
  emails_sent: number;
  conversions: number;
  mrr_generated: number;
  reply_rate: number;
}

export default function NewRegistrationsDashboard() {
  const [metrics, setMetrics] = useState<DashboardMetrics | null>(null);
  const [countryMetrics, setCountryMetrics] = useState<CountryMetrics[]>([]);
  const [industryMetrics, setIndustryMetrics] = useState<IndustryMetrics[]>([]);
  const [timeSeriesData, setTimeSeriesData] = useState<any[]>([]);
  const [loading, setLoading] = useState(true);

  // Fetch dashboard data
  async function fetchMetrics() {
    try {
      // Get overall metrics from view
      const { data: metricsData, error: metricsError } = await supabase
        .from('cold_email.v_registration_metrics')
        .select('*')
        .single();

      if (metricsError) throw metricsError;
      setMetrics(metricsData);

      // Get country metrics
      const { data: countryData, error: countryError } = await supabase
        .from('cold_email.v_registration_by_country')
        .select('*')
        .order('conversions', { ascending: false })
        .limit(10);

      if (countryError) throw countryError;
      setCountryMetrics(countryData || []);

      // Get industry metrics
      const { data: industryData, error: industryError } = await supabase
        .from('cold_email.v_registration_by_industry')
        .select('*')
        .order('conversions', { ascending: false })
        .limit(10);

      if (industryError) throw industryError;
      setIndustryMetrics(industryData || []);

      // Get time series data (last 30 days)
      const { data: timeData, error: timeError } = await supabase
        .from('cold_email.registration_daily_stats')
        .select('stat_date, emails_sent, emails_opened, converted_to_trial, mrr_generated')
        .order('stat_date', { ascending: true })
        .gte('stat_date', new Date(Date.now() - 30 * 24 * 60 * 60 * 1000).toISOString().split('T')[0]);

      if (timeError) throw timeError;
      setTimeSeriesData(timeData || []);
    } catch (error) {
      console.error('Failed to fetch metrics:', error);
    } finally {
      setLoading(false);
    }
  }

  useEffect(() => {
    fetchMetrics();

    // Refresh every 30 seconds
    const interval = setInterval(fetchMetrics, 30000);
    return () => clearInterval(interval);
  }, []);

  if (loading) {
    return (
      <div className="p-8">
        <Text>Loading metrics...</Text>
      </div>
    );
  }

  return (
    <div className="p-8 space-y-8">
      {/* Header */}
      <div className="flex justify-between items-center">
        <div>
          <h1 className="text-3xl font-bold">New Registrations</h1>
          <Text className="text-gray-600 mt-1">Phase 1: Real-time company detection & email</Text>
        </div>
        <Button onClick={fetchMetrics}>Refresh Now</Button>
      </div>

      {/* Key Metrics */}
      {metrics && (
        <Grid numItemsSm={2} numItemsLg={4} className="gap-6">
          <Card>
            <Flex justifyContent="between">
              <div>
                <Text className="text-gray-600">New Registrations</Text>
                <Metric>{metrics.total_registrations.toLocaleString()}</Metric>
              </div>
              <Badge className="mt-2">Total</Badge>
            </Flex>
          </Card>

          <Card>
            <Flex justifyContent="between">
              <div>
                <Text className="text-gray-600">Emails Sent</Text>
                <Metric>{metrics.emails_sent.toLocaleString()}</Metric>
              </div>
              <Badge className="mt-2">{metrics.open_rate?.toFixed(1)}% open</Badge>
            </Flex>
          </Card>

          <Card>
            <Flex justifyContent="between">
              <div>
                <Text className="text-gray-600">Replies</Text>
                <Metric>{metrics.emails_replied.toLocaleString()}</Metric>
              </div>
              <Badge className="mt-2">{metrics.reply_rate?.toFixed(1)}% rate</Badge>
            </Flex>
          </Card>

          <Card>
            <Flex justifyContent="between">
              <div>
                <Text className="text-gray-600">Conversions</Text>
                <Metric>{metrics.converted_to_trial.toLocaleString()}</Metric>
              </div>
              <Badge className="mt-2">{metrics.trial_conversion_rate?.toFixed(1)}%</Badge>
            </Flex>
          </Card>
        </Grid>
      )}

      {/* Revenue Impact */}
      {metrics && (
        <Card>
          <div className="flex justify-between items-end">
            <div>
              <Text className="text-gray-600">MRR Generated</Text>
              <Metric>${metrics.mrr_generated?.toLocaleString(undefined, { maximumFractionDigits: 0 })}</Metric>
              <Text className="text-sm text-green-600 mt-2">
                ↑ {((metrics.converted_to_trial || 0) * 500).toLocaleString()} monthly revenue potential
              </Text>
            </div>
            <div className="text-right">
              <Text className="text-gray-600">Expected Monthly</Text>
              <Metric>${((metrics.total_registrations || 0) * 0.08 * 500).toLocaleString(undefined, { maximumFractionDigits: 0 })}</Metric>
              <Text className="text-sm text-gray-500 mt-2">At 8% conversion, $500 MRR</Text>
            </div>
          </div>
        </Card>
      )}

      {/* Performance Over Time */}
      {timeSeriesData.length > 0 && (
        <Card>
          <Text className="font-semibold mb-4">30-Day Performance</Text>
          <LineChart
            data={timeSeriesData}
            index="stat_date"
            categories={['emails_sent', 'emails_opened', 'converted_to_trial']}
            colors={['blue', 'green', 'purple']}
            showLegend={true}
            showTooltip={true}
          />
        </Card>
      )}

      {/* Top Countries */}
      <div className="grid grid-cols-1 lg:grid-cols-2 gap-6">
        <Card>
          <Text className="font-semibold mb-4">Top Countries</Text>
          <div className="space-y-3">
            {countryMetrics.map((country) => (
              <div key={country.country_code} className="flex justify-between items-center p-3 bg-gray-50 rounded">
                <div>
                  <Text className="font-medium">{country.country}</Text>
                  <Text className="text-sm text-gray-600">{country.total_registrations} registrations</Text>
                </div>
                <div className="text-right">
                  <Metric>{country.conversions}</Metric>
                  <Text className="text-sm text-gray-600">${country.mrr_generated?.toLocaleString()}</Text>
                </div>
              </div>
            ))}
          </div>
        </Card>

        {/* Top Industries */}
        <Card>
          <Text className="font-semibold mb-4">Top Industries</Text>
          <div className="space-y-3">
            {industryMetrics.map((industry) => (
              <div key={industry.industry} className="flex justify-between items-center p-3 bg-gray-50 rounded">
                <div>
                  <Text className="font-medium capitalize">{industry.industry}</Text>
                  <Text className="text-sm text-gray-600">{industry.total_registrations} registrations</Text>
                </div>
                <div className="text-right">
                  <Metric>{industry.conversions}</Metric>
                  <Text className="text-sm text-gray-600">{industry.reply_rate?.toFixed(1)}% reply</Text>
                </div>
              </div>
            ))}
          </div>
        </Card>
      </div>

      {/* Conversion Funnel */}
      {metrics && (
        <Card>
          <Text className="font-semibold mb-6">Conversion Funnel</Text>
          <div className="space-y-4">
            <div>
              <Flex justifyContent="between">
                <Text>Registrations Detected</Text>
                <Metric>{metrics.total_registrations.toLocaleString()}</Metric>
              </Flex>
              <div className="bg-blue-200 h-2 rounded mt-2" style={{ width: '100%' }} />
            </div>

            <div>
              <Flex justifyContent="between">
                <Text>Emails Sent</Text>
                <Metric>{metrics.emails_sent.toLocaleString()} ({((metrics.emails_sent / metrics.total_registrations) * 100).toFixed(1)}%)</Metric>
              </Flex>
              <div className="bg-blue-300 h-2 rounded mt-2" style={{ width: `${(metrics.emails_sent / metrics.total_registrations) * 100}%` }} />
            </div>

            <div>
              <Flex justifyContent="between">
                <Text>Emails Opened</Text>
                <Metric>{metrics.emails_opened.toLocaleString()} ({((metrics.emails_opened / metrics.emails_sent) * 100).toFixed(1)}%)</Metric>
              </Flex>
              <div className="bg-green-300 h-2 rounded mt-2" style={{ width: `${(metrics.emails_opened / metrics.emails_sent) * 100}%` }} />
            </div>

            <div>
              <Flex justifyContent="between">
                <Text>Emails Replied</Text>
                <Metric>{metrics.emails_replied.toLocaleString()} ({((metrics.emails_replied / metrics.emails_opened) * 100).toFixed(1)}%)</Metric>
              </Flex>
              <div className="bg-purple-300 h-2 rounded mt-2" style={{ width: `${(metrics.emails_replied / metrics.emails_opened) * 100}%` }} />
            </div>

            <div>
              <Flex justifyContent="between">
                <Text>Converted to Trial</Text>
                <Metric>{metrics.converted_to_trial.toLocaleString()} ({((metrics.converted_to_trial / metrics.emails_replied) * 100).toFixed(1)}%)</Metric>
              </Flex>
              <div className="bg-green-500 h-2 rounded mt-2" style={{ width: `${(metrics.converted_to_trial / metrics.emails_replied) * 100}%` }} />
            </div>
          </div>
        </Card>
      )}

      {/* Stats */}
      <Card>
        <Text className="font-semibold mb-4">Phase 1 Target vs Actual</Text>
        <Grid numItemsSm={2} numItemsLg={3} className="gap-4">
          <div>
            <Text className="text-gray-600">Daily Emails Target</Text>
            <Metric>3,240</Metric>
            <Text className="text-sm mt-1">Expected per day</Text>
          </div>
          <div>
            <Text className="text-gray-600">Daily Conversions Target</Text>
            <Metric>311</Metric>
            <Text className="text-sm mt-1">At 8-12% conversion</Text>
          </div>
          <div>
            <Text className="text-gray-600">Monthly Revenue Potential</Text>
            <Metric>$467K</Metric>
            <Text className="text-sm mt-1">At full volume</Text>
          </div>
        </Grid>
      </Card>
    </div>
  );
}
