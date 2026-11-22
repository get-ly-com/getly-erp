-- 982: Bank statement import takes MT940 (SWIFT statements, the usual export in the Gulf, South Asia, Africa,
-- Asia and corporate Europe) and mobile money statements (M-Pesa, MTN MoMo, Airtel Money and similar CSVs),
-- alongside CSV, OFX/QFX and CAMT.053. Parsing happens in the browser; this only lets the two new sources in.

ALTER TABLE accounting.feed_transactions DROP CONSTRAINT IF EXISTS feed_transactions_source_check;
ALTER TABLE accounting.feed_transactions ADD CONSTRAINT feed_transactions_source_check
  CHECK (source = ANY (ARRAY['plaid', 'gocardless_bank_data', 'saltedge', 'csv', 'ofx', 'camt053', 'mt940', 'mobile_money']));

DO $migration$
DECLARE
  def TEXT := pg_get_functiondef('accounting.ingest_feed_transactions(uuid,uuid,uuid,text,jsonb)'::regprocedure);
BEGIN
  IF position('''mt940''' IN def) = 0 THEN
    def := replace(def, E'IF p_source NOT IN (''plaid'', ''gocardless_bank_data'', ''saltedge'', ''csv'', ''ofx'', ''camt053'')',
      E'IF p_source NOT IN (''plaid'', ''gocardless_bank_data'', ''saltedge'', ''csv'', ''ofx'', ''camt053'', ''mt940'', ''mobile_money'')');
    IF position('''mt940''' IN def) = 0 THEN RAISE EXCEPTION '982: could not patch accounting.ingest_feed_transactions'; END IF;
    EXECUTE def;
  END IF;
END;
$migration$;
