-- 1623: Weather Disruption Intelligence
-- Real-time satellite & weather data: port disruptions, natural disasters, climate events

create table disruption.weather_zones (
  id uuid primary key default gen_random_uuid(),
  region_code text not null, -- 'APAC', 'EMEA', 'AMER', 'specific_port'
  lat numeric not null,
  lng numeric not null,
  radius_km int not null, -- coverage radius
  region_name text,
  key_ports text[], -- ports in this zone
  key_industries text[], -- trades most affected
  primary_hazards text[], -- ['typhoon', 'monsoon', 'hurricane', 'earthquake', 'flood']
  created_at timestamptz not null default now()
);
alter table disruption.weather_zones enable row level security;
create index disruption_weather_zones_region on disruption.weather_zones(region_code);

-- Current weather events: real-time storms, weather warnings
create table disruption.weather_events (
  id uuid primary key default gen_random_uuid(),
  event_id text unique,
  event_type text not null check (event_type in ('tropical_storm', 'typhoon', 'hurricane', 'monsoon', 'flood', 'drought', 'heat_wave', 'cold_snap', 'snow', 'earthquake')),
  severity_level int check (severity_level >= 1 and severity_level <= 5), -- 1-5 scale (Cat 1-5 hurricane equivalent)
  lat numeric not null,
  lng numeric not null,
  affected_zones uuid[], -- zones it impacts
  expected_duration_hours int,
  expected_intensity text, -- 'weak', 'moderate', 'strong', 'extreme'
  movement_direction text, -- compass direction
  movement_speed_kmh numeric,
  forecast_track jsonb, -- array of lat/lng points over next 7 days
  current_status text check (current_status in ('tracking', 'alert', 'warning', 'impact', 'recovery')),
  impact_summary text,
  source jsonb, -- {'provider': 'noaa', 'timestamp': 'iso8601'}
  detected_at timestamptz not null default now(),
  expected_impact_start timestamptz,
  expected_impact_end timestamptz
);
alter table disruption.weather_events enable row level security;
create index disruption_weather_events_severity on disruption.weather_events(severity_level);
create index disruption_weather_events_zones on disruption.weather_events using gin(affected_zones);

-- Sea state conditions: wave height, wind, visibility for shipping
create table disruption.sea_conditions (
  id uuid primary key default gen_random_uuid(),
  port_code text not null, -- 'USLA', 'SGSIN', etc
  region_code text not null,
  wave_height_meters numeric,
  wind_speed_kmh numeric,
  wind_direction text,
  visibility_km numeric,
  sea_state_index int check (sea_state_index >= 0 and sea_state_index <= 9), -- Beaufort scale
  shipping_forecast text check (shipping_forecast in ('safe', 'caution', 'warning', 'restricted', 'closed')),
  visibility_forecast text check (visibility_forecast in ('excellent', 'good', 'moderate', 'poor', 'restricted')),
  ideal_vessel_size_teu int, -- max TEU recommended (0 = closed)
  port_operations_impact text, -- 'normal', 'slow', 'suspended'
  forecast_window_hours int default 48,
  source jsonb,
  measured_at timestamptz not null default now(),
  next_update timestamptz
);
alter table disruption.sea_conditions enable row level security;
create index disruption_sea_conditions_port on disruption.sea_conditions(port_code);

-- Natural disaster zones: earthquakes, tsunamis, volcanic activity
create table disruption.natural_disaster_zones (
  id uuid primary key default gen_random_uuid(),
  disaster_type text not null check (disaster_type in ('earthquake', 'tsunami', 'volcanic', 'landslide', 'avalanche')),
  lat numeric not null,
  lng numeric not null,
  magnitude numeric, -- for earthquakes, Richter scale
  depth_km numeric,
  affected_ports text[],
  affected_roads text[],
  affected_airports text[],
  damage_assessment text check (damage_assessment in ('minor', 'moderate', 'severe', 'catastrophic')),
  estimated_recovery_days int,
  confirmed_at timestamptz,
  expected_resolution_date date,
  source jsonb
);
alter table disruption.natural_disaster_zones enable row level security;
create index disruption_disaster_lat_lng on disruption.natural_disaster_zones(lat, lng);

-- Climate-related supply chain impacts: monsoon seasons, drought patterns
create table disruption.seasonal_patterns (
  id uuid primary key default gen_random_uuid(),
  region_code text not null,
  country_code text not null,
  season text not null check (season in ('monsoon_start', 'monsoon_peak', 'monsoon_end', 'dry_season', 'wet_season', 'hurricane_season')),
  year_month text not null, -- 'YYYY-MM'
  expected_impact text, -- description
  affected_industries text[], -- trade codes most affected
  supply_chain_risk_level text check (supply_chain_risk_level in ('low', 'medium', 'high', 'critical')),
  expected_duration_days int,
  historical_impact jsonb, -- past impact data
  created_at timestamptz not null default now()
);
alter table disruption.seasonal_patterns enable row level security;
create index disruption_seasonal_patterns_key on disruption.seasonal_patterns(country_code, year_month);

-- Infrastructure damage/repair tracking: roads, ports, airports
create table disruption.infrastructure_status (
  id uuid primary key default gen_random_uuid(),
  infrastructure_type text not null check (infrastructure_type in ('port', 'airport', 'highway', 'rail', 'bridge', 'facility')),
  infrastructure_code text not null,
  infrastructure_name text,
  country_code text not null,
  damage_type text, -- 'flooding', 'structural', 'equipment', 'labor_shortage'
  damage_severity text check (damage_severity in ('minor', 'moderate', 'severe')),
  current_operational_capacity_pct numeric check (current_operational_capacity_pct >= 0 and current_operational_capacity_pct <= 100),
  normal_capacity_pct numeric default 100,
  estimated_repair_days int,
  repair_start_date date,
  estimated_completion_date date,
  supply_chain_impact text, -- 'minimal', 'significant', 'critical'
  source jsonb,
  discovered_at timestamptz not null default now(),
  last_updated timestamptz
);
alter table disruption.infrastructure_status enable row level security;
create index disruption_infra_status_country on disruption.infrastructure_status(country_code);
create index disruption_infra_status_type on disruption.infrastructure_status(infrastructure_type);

-- Weather forecast impact on supply chain: AI assessment
create table disruption.weather_supply_impact (
  id uuid primary key default gen_random_uuid(),
  weather_event_id uuid references disruption.weather_events(id),
  port_code text not null,
  industry_code text not null, -- trade code
  risk_level text check (risk_level in ('low', 'medium', 'high', 'critical')),
  estimated_delay_hours numeric,
  estimated_cost_impact_usd numeric,
  confidence_pct numeric check (confidence_pct >= 0 and confidence_pct <= 100),
  recommended_action text, -- 'reroute', 'delay_order', 'increase_inventory', 'prepone_order'
  calculated_at timestamptz not null default now()
);
alter table disruption.weather_supply_impact enable row level security;
create index disruption_weather_impact_event on disruption.weather_supply_impact(weather_event_id);

grant select on all tables in schema disruption to authenticated;
grant insert, update on disruption.weather_events, disruption.sea_conditions, disruption.infrastructure_status to authenticated;
