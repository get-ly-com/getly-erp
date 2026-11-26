-- 1622: Geopolitical Risk Scoring Engine
-- Real-time country risk assessment: tariffs, sanctions, trade wars, political instability

create table disruption.geopolitical_risk_index (
  id uuid primary key default gen_random_uuid(),
  country_code text not null unique, -- 'US', 'CH', 'RU', 'IR', etc (3-letter ISO)
  overall_risk_score numeric not null check (overall_risk_score >= 0 and overall_risk_score <= 100),
  trade_tension_score numeric not null check (trade_tension_score >= 0 and trade_tension_score <= 100), -- US-China tensions, etc
  sanction_level text check (sanction_level in ('none', 'low', 'medium', 'high', 'critical')),
  tariff_volatility_score numeric not null check (tariff_volatility_score >= 0 and tariff_volatility_score <= 100), -- likelihood of change
  currency_stability_score numeric not null check (currency_stability_score >= 0 and currency_stability_score <= 100),
  political_stability_score numeric not null check (political_stability_score >= 0 and political_stability_score <= 100),
  port_disruption_risk_score numeric, -- strikes, closures, congestion
  labor_unrest_score numeric, -- strikes, wage disputes
  covid_impact_level text check (covid_impact_level in ('none', 'low', 'medium', 'high')), -- if applicable
  key_events text[], -- ['new tariff', 'sanctions', 'port strike']
  watch_list boolean default false,
  source_feeds text[] default '{}', -- ['reuters', 'bloomberg', 'wsj', 'gov_sources']
  last_updated timestamptz not null default now(),
  next_review timestamptz
);
alter table disruption.geopolitical_risk_index enable row level security;
create index disruption_geo_risk_overall on disruption.geopolitical_risk_index(overall_risk_score desc);
create index disruption_geo_risk_watch on disruption.geopolitical_risk_index(watch_list);

-- Country-to-country trade relationships: tariff rates, trade agreements, tensions
create table disruption.bilateral_trade_relations (
  id uuid primary key default gen_random_uuid(),
  exporting_country_code text not null,
  importing_country_code text not null,
  base_tariff_rate numeric not null, -- %
  current_tariff_rate numeric not null, -- % (can change with new sanctions/deals)
  tariff_last_changed timestamptz,
  trade_agreement text, -- 'USMCA', 'EU', 'CPTPP', etc
  sanctions_applied boolean default false,
  sanctions_detail text, -- specific product categories sanctioned
  trade_volume_annual numeric, -- $USD annually
  risk_level text check (risk_level in ('stable', 'monitored', 'elevated', 'critical')),
  retaliation_risk boolean default false,
  next_tariff_review date,
  source_detail jsonb, -- {'source': 'us_trade_office', 'date': '2026-11-01', 'link': 'url'}
  last_updated timestamptz not null default now()
);
alter table disruption.bilateral_trade_relations enable row level security;
create index disruption_trade_relations_key on disruption.bilateral_trade_relations(exporting_country_code, importing_country_code);
create index disruption_trade_relations_risk on disruption.bilateral_trade_relations(risk_level);

-- Port operations status: real-time port disruption tracking
create table disruption.port_status (
  id uuid primary key default gen_random_uuid(),
  port_code text not null, -- 'USLA' (Los Angeles), 'SGSIN' (Singapore), etc
  port_name text not null,
  country_code text not null,
  operational_status text not null check (operational_status in ('normal', 'congested', 'strikes', 'closed', 'force_majeure')),
  congestion_level int check (congestion_level >= 0 and congestion_level <= 100), -- container days beyond normal
  average_dwell_time_hours numeric, -- container handling time
  vessel_wait_time_hours numeric, -- vessels waiting to dock
  disruption_reason text, -- 'labor strike', 'weather', 'mechanical failure', etc
  estimated_recovery_date date,
  source jsonb, -- {'source': 'port_authority', 'timestamp': 'iso8601'}
  last_updated timestamptz not null default now(),
  next_check timestamptz
);
alter table disruption.port_status enable row level security;
create index disruption_port_status_country on disruption.port_status(country_code);
create index disruption_port_status_operational on disruption.port_status(operational_status);

-- Trade corridor health: assess key shipping lanes and routes
create table disruption.trade_corridors (
  id uuid primary key default gen_random_uuid(),
  corridor_name text not null, -- 'Suez-Europe', 'Panama-Asia', 'Singapore-Australia'
  origin_region text not null, -- 'Middle East', 'Central America', 'Southeast Asia'
  destination_region text not null,
  transport_mode text not null check (transport_mode in ('sea', 'air', 'rail', 'truck')),
  health_status text not null check (health_status in ('normal', 'monitored', 'disrupted', 'closed')),
  average_transit_days numeric not null,
  current_transit_days numeric, -- may be higher if disrupted
  disruption_reason text,
  vessels_affected int, -- if applicable
  estimated_recovery_date date,
  alternative_routes text[], -- backup corridors
  additional_cost_pct numeric, -- cost premium if using alternative
  source_data jsonb,
  last_updated timestamptz not null default now()
);
alter table disruption.trade_corridors enable row level security;
create index disruption_corridors_health on disruption.trade_corridors(health_status);

-- Sanctions list cache: US OFAC, EU, UN, UK
create table disruption.sanctions_list (
  id uuid primary key default gen_random_uuid(),
  entity_name text not null,
  entity_type text not null check (entity_type in ('company', 'individual', 'government', 'product')),
  country_code text not null,
  list_source text not null check (list_source in ('us_ofac', 'eu_esgl', 'un_sc', 'uk_soa')),
  list_name text not null,
  sanction_reason text,
  date_added date,
  date_updated timestamptz,
  relevant_industries text[], -- which trades affected
  source_url text,
  verified boolean default false
);
alter table disruption.sanctions_list enable row level security;
create index disruption_sanctions_entity on disruption.sanctions_list(entity_name);
create index disruption_sanctions_country on disruption.sanctions_list(country_code);
create index disruption_sanctions_source on disruption.sanctions_list(list_source);

-- Tariff change announcements: future tariff changes to track
create table disruption.tariff_announcements (
  id uuid primary key default gen_random_uuid(),
  announcement_id text not null unique, -- government ID
  country_code text not null,
  source_country text, -- if bilateral tariff
  target_country text,
  product_categories text[] not null, -- HS codes affected
  current_rate numeric,
  new_rate numeric,
  effective_date date not null,
  implementation_phase text, -- 'announced', 'consultation', 'final', 'implemented'
  reaction_index int, -- market reaction (-100 to +100)
  source_url text,
  raw_announcement jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table disruption.tariff_announcements enable row level security;
create index disruption_tariff_effective on disruption.tariff_announcements(effective_date);
create index disruption_tariff_country on disruption.tariff_announcements(country_code);

-- Government alert feeds: RSS feeds from customs, trade offices, etc
create table disruption.government_alerts (
  id uuid primary key default gen_random_uuid(),
  alert_id text unique,
  country_code text not null,
  alert_type text not null check (alert_type in ('customs_regulation', 'export_control', 'trade_agreement', 'tariff_change', 'emergency')),
  title text not null,
  description text,
  affected_hs_codes text[], -- product codes
  effective_date date,
  source_url text,
  raw_feed jsonb,
  fetched_at timestamptz default now()
);
alter table disruption.government_alerts enable row level security;
create index disruption_govt_alerts_country on disruption.government_alerts(country_code);
create index disruption_govt_alerts_type on disruption.government_alerts(alert_type);

grant select on all tables in schema disruption to authenticated;
grant insert, update on disruption.geopolitical_risk_index, disruption.port_status, disruption.trade_corridors to authenticated;
