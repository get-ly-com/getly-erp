-- Migration 3162: Price Discovery Configuration

CREATE TABLE ai_commerce.price_discovery_config (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_type TEXT NOT NULL UNIQUE,
  base_algorithm TEXT NOT NULL,
  min_price NUMERIC(18, 2),
  max_price NUMERIC(18, 2),
  price_increment NUMERIC(18, 4),
  algorithm_config JSONB DEFAULT '{}',
  created_at TIMESTAMP DEFAULT now(),
  updated_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_price_discovery_type ON ai_commerce.price_discovery_config(transaction_type);

CREATE TABLE ai_commerce.market_price_history (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  transaction_type TEXT NOT NULL,
  price_point NUMERIC(18, 2) NOT NULL,
  sample_size INTEGER DEFAULT 1,
  recorded_at TIMESTAMP DEFAULT now()
);

CREATE INDEX idx_market_price_history_type ON ai_commerce.market_price_history(transaction_type);
CREATE INDEX idx_market_price_history_recorded ON ai_commerce.market_price_history(recorded_at DESC);
CREATE INDEX idx_market_price_history_type_recorded ON ai_commerce.market_price_history(transaction_type, recorded_at DESC);

ALTER TABLE ai_commerce.price_discovery_config ENABLE ROW LEVEL SECURITY;
ALTER TABLE ai_commerce.market_price_history ENABLE ROW LEVEL SECURITY;

CREATE POLICY "price_discovery_config_public" ON ai_commerce.price_discovery_config FOR SELECT USING (true);
CREATE POLICY "market_price_history_public" ON ai_commerce.market_price_history FOR SELECT USING (true);
