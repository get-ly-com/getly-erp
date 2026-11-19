-- Run after supabase-migration-083.
-- IAS 36 impairment of fixed assets and IAS 2 net realisable value write-downs of stock.
--
-- IAS 36: when an asset's recoverable amount (the higher of fair value less costs of disposal and
-- value in use) is below its carrying amount, the difference is an impairment loss:
-- Dr 6160 Impairment Losses / Cr the asset's accumulated depreciation account. Later depreciation
-- spreads the reduced carrying amount over the remaining life. A reversal is allowed up to the
-- carrying amount the asset would have had with no impairment.
--
-- IAS 2: stock is carried at the lower of cost and net realisable value. A write-down reduces the
-- item's stock value and average cost and posts Dr 5110 Inventory Write-downs / Cr 1400 Inventory,
-- so the stock ledger and the Inventory account stay equal.

INSERT INTO accounting.accounts (tenant_id, code, name, type, is_system, is_cash)
SELECT t.id, a.code, a.name, 'expense', true, false FROM public.tenants t
CROSS JOIN (VALUES ('6160', 'Impairment Losses'), ('5110', 'Inventory Write-downs')) a(code, name)
ON CONFLICT (tenant_id, code) DO NOTHING;

ALTER TABLE accounting.journal_entries DROP CONSTRAINT journal_entries_source_type_check;
ALTER TABLE accounting.journal_entries ADD CONSTRAINT journal_entries_source_type_check CHECK (source_type IN (
  'asset', 'bank', 'bill', 'closing', 'credit_note', 'depreciation', 'ecl', 'expense', 'fx_revaluation',
  'hr_expense', 'hr_expense_payment', 'impairment', 'intercompany', 'invoice', 'invoice_cost', 'invoice_payment',
  'lease', 'lease_period', 'manual', 'nrv_writedown', 'payment', 'payroll', 'payroll_payment', 'payroll_tax',
  'revenue', 'spend_advance', 'spend_advance_return', 'spend_card_payment', 'spend_card_txn', 'stock_adjustment',
  'vendor_credit'
));

-- 1. IAS 36
CREATE TABLE accounting.asset_impairments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  asset_id UUID NOT NULL REFERENCES accounting.fixed_assets(id) ON DELETE CASCADE,
  test_date DATE NOT NULL,
  carrying_before NUMERIC(14, 2) NOT NULL,
  recoverable_amount NUMERIC(14, 2) NOT NULL CHECK (recoverable_amount >= 0),
  amount NUMERIC(14, 2) NOT NULL,          -- positive = loss, negative = reversal
  reason TEXT NOT NULL CHECK (length(trim(reason)) BETWEEN 1 AND 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_asset_impairments_asset ON accounting.asset_impairments (asset_id);
ALTER TABLE accounting.asset_impairments ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON accounting.asset_impairments FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON accounting.asset_impairments TO authenticated;

CREATE FUNCTION accounting.impairment_net(p_asset uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT coalesce(sum(amount), 0) FROM accounting.asset_impairments WHERE asset_id = p_asset;
$function$;

CREATE FUNCTION accounting.carrying_amount(p_asset uuid)
 RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
  SELECT a.cost - coalesce((SELECT sum(d.amount) FROM accounting.depreciation_lines d WHERE d.asset_id = a.id), 0)
    - accounting.impairment_net(a.id)
  FROM accounting.fixed_assets a WHERE a.id = p_asset;
$function$;

CREATE FUNCTION accounting.test_impairment(p_tenant uuid, p_asset uuid, p_date date, p_recoverable numeric, p_reason text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  a accounting.fixed_assets;
  v_carrying NUMERIC;
  v_amount NUMERIC;
  v_months INT;
  v_base NUMERIC;
  v_cap NUMERIC;
  v_entry UUID;
  v_loss_acct UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  SELECT * INTO a FROM accounting.fixed_assets WHERE id = p_asset AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR a.status <> 'active' THEN
    RAISE EXCEPTION 'Only active assets can be tested for impairment';
  END IF;
  IF p_date IS NULL OR p_date > current_date OR p_date < a.start_date THEN
    RAISE EXCEPTION 'Choose a test date between the asset''s start date and today';
  END IF;
  IF p_recoverable IS NULL OR p_recoverable < 0 THEN
    RAISE EXCEPTION 'Enter the recoverable amount';
  END IF;
  IF nullif(trim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Say what indicated impairment, and how the recoverable amount was worked out';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 5));   -- same lock as depreciation runs

  v_carrying := accounting.carrying_amount(p_asset);
  v_amount := round(v_carrying - p_recoverable, 2);

  IF v_amount < 0 THEN
    -- A reversal: never above what the carrying amount would be with no impairment ever booked
    SELECT count(*) INTO v_months FROM accounting.depreciation_lines WHERE asset_id = p_asset;
    v_base := a.cost - a.salvage;
    v_cap := (a.cost - least(v_base, round(v_base / a.life_months, 2) * v_months)) - v_carrying;
    v_cap := least(greatest(v_cap, 0), accounting.impairment_net(p_asset));
    v_amount := greatest(v_amount, -v_cap);
  END IF;

  IF v_amount = 0 THEN
    RETURN jsonb_build_object('carrying', v_carrying, 'amount', 0, 'message',
      CASE WHEN p_recoverable >= v_carrying THEN 'Recoverable amount covers the carrying amount, so there is no impairment'
        ELSE 'Nothing to change' END);
  END IF;

  v_loss_acct := accounting.account_by_code(p_tenant, '6160');
  v_entry := accounting.insert_entry(p_tenant, p_date,
    CASE WHEN v_amount > 0 THEN 'Impairment of ' ELSE 'Impairment reversal for ' END || a.name, 'impairment', p_asset, NULL,
    jsonb_build_array(
      jsonb_build_object('account_id', v_loss_acct, 'debit', greatest(v_amount, 0), 'credit', greatest(-v_amount, 0)),
      jsonb_build_object('account_id', a.accumulated_account_id, 'debit', greatest(-v_amount, 0), 'credit', greatest(v_amount, 0))
    ));
  INSERT INTO accounting.asset_impairments (tenant_id, asset_id, test_date, carrying_before, recoverable_amount, amount,
      reason, entry_id, created_by)
    VALUES (p_tenant, p_asset, p_date, v_carrying, round(p_recoverable, 2), v_amount, trim(p_reason), v_entry, auth.uid());
  RETURN jsonb_build_object('carrying', v_carrying, 'amount', v_amount, 'entry_id', v_entry);
END;
$function$;

-- Depreciation spreads what's left after impairment over the remaining months.
-- Assets never impaired keep exactly the charge they had before.
CREATE OR REPLACE FUNCTION accounting.run_depreciation(p_tenant uuid, p_through date)
 RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  first_month DATE;
  this_month DATE;
  month_end DATE;
  asset accounting.fixed_assets;
  booked NUMERIC;
  months_done INT;
  base NUMERIC;
  impaired NUMERIC;
  charge NUMERIC;
  entry_lines JSONB;
  charges JSONB;
  new_entry UUID;
  posted INT := 0;
BEGIN
  PERFORM accounting.require_member(p_tenant);
  IF p_through IS NULL THEN
    RAISE EXCEPTION 'Choose a date';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended(p_tenant::text, 5));

  SELECT min(date_trunc('month', start_date)::date) INTO first_month
    FROM accounting.fixed_assets WHERE tenant_id = p_tenant AND status = 'active';
  IF first_month IS NULL THEN
    RETURN 0;
  END IF;

  this_month := first_month;
  LOOP
    month_end := (this_month + interval '1 month' - interval '1 day')::date;
    EXIT WHEN month_end > p_through;

    entry_lines := '[]'::jsonb;
    charges := '[]'::jsonb;

    FOR asset IN
      SELECT a.* FROM accounting.fixed_assets a
      WHERE a.tenant_id = p_tenant AND a.status = 'active'
        AND date_trunc('month', a.start_date)::date <= this_month
        AND NOT EXISTS (SELECT 1 FROM accounting.depreciation_lines d WHERE d.asset_id = a.id AND d.period = this_month)
    LOOP
      SELECT coalesce(sum(amount), 0), count(*) INTO booked, months_done
        FROM accounting.depreciation_lines WHERE asset_id = asset.id;
      base := asset.cost - asset.salvage;
      impaired := accounting.impairment_net(asset.id);
      IF impaired = 0 THEN
        charge := CASE WHEN months_done + 1 >= asset.life_months
          THEN base - booked
          ELSE least(round(base / asset.life_months, 2), base - booked)
        END;
      ELSE
        charge := CASE WHEN months_done + 1 >= asset.life_months
          THEN greatest(base - booked - impaired, 0)
          ELSE greatest(least(round((base - booked - impaired) / (asset.life_months - months_done), 2), base - booked - impaired), 0)
        END;
      END IF;

      IF charge > 0 THEN
        entry_lines := entry_lines
          || jsonb_build_object('account_id', asset.expense_account_id, 'debit', charge)
          || jsonb_build_object('account_id', asset.accumulated_account_id, 'credit', charge);
        charges := charges || jsonb_build_object('asset_id', asset.id, 'amount', charge);
      END IF;
    END LOOP;

    IF jsonb_array_length(charges) > 0 THEN
      new_entry := accounting.insert_entry(
        p_tenant, month_end, 'Depreciation for ' || to_char(this_month, 'Mon YYYY'), 'depreciation', NULL, NULL, entry_lines
      );
      INSERT INTO accounting.depreciation_lines (tenant_id, asset_id, period, amount, entry_id)
        SELECT p_tenant, (c->>'asset_id')::uuid, this_month, (c->>'amount')::numeric, new_entry
        FROM jsonb_array_elements(charges) c;
      posted := posted + 1;
    END IF;

    this_month := (this_month + interval '1 month')::date;
  END LOOP;

  RETURN posted;
END;
$function$;

-- Disposal clears depreciation and impairment together, since both sit in the accumulated account
CREATE OR REPLACE FUNCTION accounting.dispose_asset(p_tenant uuid, p_asset uuid, p_date date, p_proceeds numeric, p_account uuid)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  asset accounting.fixed_assets;
  accumulated NUMERIC;
  proceeds NUMERIC := round(coalesce(p_proceeds, 0), 2);
  loss NUMERIC;
  entry_lines JSONB;
BEGIN
  PERFORM accounting.require_member(p_tenant);

  SELECT * INTO asset FROM accounting.fixed_assets WHERE id = p_asset AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Not found';
  END IF;
  IF asset.status <> 'active' THEN
    RAISE EXCEPTION 'This asset has already been disposed of';
  END IF;
  IF proceeds < 0 THEN
    RAISE EXCEPTION 'Enter a valid amount';
  END IF;
  IF proceeds > 0 AND NOT EXISTS (
    SELECT 1 FROM accounting.accounts WHERE id = p_account AND tenant_id = p_tenant AND is_cash AND is_active
  ) THEN
    RAISE EXCEPTION 'Choose a cash or bank account';
  END IF;

  SELECT coalesce(sum(amount), 0) + accounting.impairment_net(p_asset) INTO accumulated
    FROM accounting.depreciation_lines WHERE asset_id = p_asset;
  loss := asset.cost - accumulated - proceeds;

  entry_lines := jsonb_build_array(jsonb_build_object('account_id', asset.asset_account_id, 'credit', asset.cost));
  IF accumulated > 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', asset.accumulated_account_id, 'debit', accumulated);
  END IF;
  IF proceeds > 0 THEN
    entry_lines := entry_lines || jsonb_build_object('account_id', p_account, 'debit', proceeds);
  END IF;
  IF loss <> 0 THEN
    entry_lines := entry_lines || jsonb_build_object(
      'account_id', accounting.account_by_code(p_tenant, '7000'),
      'debit', greatest(loss, 0), 'credit', greatest(-loss, 0)
    );
  END IF;

  UPDATE accounting.fixed_assets SET status = 'disposed', disposed_on = p_date WHERE id = p_asset;
  RETURN accounting.insert_entry(p_tenant, p_date, 'Disposal of ' || asset.name, 'asset', p_asset, NULL, entry_lines);
END;
$function$;

-- Book value now net of impairment (same columns as before)
CREATE OR REPLACE FUNCTION accounting.asset_register(p_tenant uuid)
 RETURNS TABLE(id uuid, name text, cost numeric, salvage numeric, life_months integer, start_date date, status text,
   disposed_on date, accumulated numeric, book_value numeric)
 LANGUAGE sql STABLE SET search_path TO ''
AS $function$
  SELECT a.id, a.name, a.cost, a.salvage, a.life_months, a.start_date, a.status, a.disposed_on,
    coalesce(sum(d.amount), 0),
    CASE WHEN a.status = 'disposed' THEN 0
      ELSE a.cost - coalesce(sum(d.amount), 0)
        -- inline, because this function runs as the caller and impairment_net is internal
        - coalesce((SELECT sum(i.amount) FROM accounting.asset_impairments i WHERE i.asset_id = a.id), 0) END
  FROM accounting.fixed_assets a
  LEFT JOIN accounting.depreciation_lines d ON d.asset_id = a.id
  WHERE a.tenant_id = p_tenant
  GROUP BY a.id
  ORDER BY a.status, a.start_date DESC, a.name;
$function$;

CREATE FUNCTION accounting.impairment_overview(p_tenant uuid)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'assets', coalesce((SELECT jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'cost', a.cost,
        'carrying', accounting.carrying_amount(a.id), 'impaired', accounting.impairment_net(a.id)) ORDER BY a.name)
      FROM accounting.fixed_assets a WHERE a.tenant_id = p_tenant AND a.status = 'active'), '[]'),
    'tests', coalesce((SELECT jsonb_agg(jsonb_build_object('id', i.id, 'asset', a.name, 'test_date', i.test_date,
        'carrying_before', i.carrying_before, 'recoverable_amount', i.recoverable_amount, 'amount', i.amount, 'reason', i.reason)
        ORDER BY i.test_date DESC, i.created_at DESC)
      FROM accounting.asset_impairments i JOIN accounting.fixed_assets a ON a.id = i.asset_id WHERE i.tenant_id = p_tenant), '[]')
  );
END;
$function$;

-- 2. IAS 2
CREATE TABLE inventory.nrv_writedowns (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id UUID NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  item_id UUID NOT NULL REFERENCES inventory.items(id) ON DELETE CASCADE,
  review_date DATE NOT NULL,
  quantity INTEGER NOT NULL,
  cost_before NUMERIC(14, 2) NOT NULL,
  nrv_per_unit NUMERIC(14, 4) NOT NULL CHECK (nrv_per_unit >= 0),
  amount NUMERIC(14, 2) NOT NULL CHECK (amount > 0),
  reason TEXT NOT NULL CHECK (length(trim(reason)) BETWEEN 1 AND 500),
  entry_id UUID REFERENCES accounting.journal_entries(id),
  created_by UUID,
  created_at TIMESTAMP DEFAULT now()
);
CREATE INDEX idx_nrv_writedowns_item ON inventory.nrv_writedowns (item_id);
ALTER TABLE inventory.nrv_writedowns ENABLE ROW LEVEL SECURITY;
CREATE POLICY tenant_rows ON inventory.nrv_writedowns FOR SELECT TO authenticated
  USING (tenant_id IN (SELECT tenant_id FROM public.tenant_members WHERE user_id = (select auth.uid())));
GRANT SELECT ON inventory.nrv_writedowns TO authenticated;

-- Selling price less costs to sell (as a % of price) is the default NRV estimate
CREATE FUNCTION inventory.nrv_review(p_tenant uuid, p_cost_to_sell_pct numeric)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO ''
AS $function$
BEGIN
  PERFORM accounting.require_member(p_tenant);
  RETURN jsonb_build_object(
    'items', coalesce((SELECT jsonb_agg(jsonb_build_object(
        'id', i.id, 'sku', i.sku, 'name', i.name, 'quantity', i.quantity, 'unit', i.unit, 'avg_cost', i.avg_cost,
        'stock_value', i.stock_value, 'price', i.price,
        'nrv_estimate', round(coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 4),
        'shortfall', greatest(round(i.stock_value - i.quantity * coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 2), 0)
      ) ORDER BY greatest(i.stock_value - i.quantity * coalesce(i.price, 0) * (1 - coalesce(p_cost_to_sell_pct, 0) / 100), 0) DESC, i.name)
      FROM inventory.items i WHERE i.tenant_id = p_tenant AND i.quantity > 0 AND i.stock_value > 0), '[]'),
    'history', coalesce((SELECT jsonb_agg(jsonb_build_object('id', w.id, 'item', i.name, 'review_date', w.review_date,
        'quantity', w.quantity, 'cost_before', w.cost_before, 'nrv_per_unit', w.nrv_per_unit, 'amount', w.amount, 'reason', w.reason)
        ORDER BY w.review_date DESC, w.created_at DESC)
      FROM inventory.nrv_writedowns w JOIN inventory.items i ON i.id = w.item_id WHERE w.tenant_id = p_tenant), '[]')
  );
END;
$function$;

CREATE FUNCTION inventory.write_down_to_nrv(p_tenant uuid, p_item uuid, p_nrv_per_unit numeric, p_date date, p_reason text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  it inventory.items;
  v_new NUMERIC;
  v_amount NUMERIC;
  v_entry UUID;
BEGIN
  PERFORM accounting.require_manager(p_tenant);
  IF p_nrv_per_unit IS NULL OR p_nrv_per_unit < 0 THEN
    RAISE EXCEPTION 'Enter the net realisable value per unit';
  END IF;
  IF p_date IS NULL OR p_date > current_date THEN
    RAISE EXCEPTION 'Choose a review date that is not in the future';
  END IF;
  IF nullif(trim(p_reason), '') IS NULL THEN
    RAISE EXCEPTION 'Say why the stock is worth less than it cost';
  END IF;
  SELECT * INTO it FROM inventory.items WHERE id = p_item AND tenant_id = p_tenant FOR UPDATE;
  IF NOT FOUND OR it.quantity <= 0 THEN
    RAISE EXCEPTION 'Only items with stock on hand can be written down';
  END IF;
  v_new := round(it.quantity * p_nrv_per_unit, 2);
  v_amount := round(it.stock_value - v_new, 2);
  IF v_amount <= 0 THEN
    RETURN jsonb_build_object('amount', 0, 'message', 'Net realisable value is at or above cost, so no write-down is needed');
  END IF;

  v_entry := accounting.insert_entry(p_tenant, p_date, 'Write-down to net realisable value: ' || it.name, 'nrv_writedown', p_item, NULL,
    accounting.transfer_lines(p_tenant, '5110', '1400', v_amount));
  UPDATE inventory.items SET stock_value = v_new, avg_cost = round(v_new / it.quantity, 4), updated_at = now() WHERE id = p_item;
  INSERT INTO inventory.nrv_writedowns (tenant_id, item_id, review_date, quantity, cost_before, nrv_per_unit, amount, reason, entry_id, created_by)
    VALUES (p_tenant, p_item, p_date, it.quantity, it.stock_value, p_nrv_per_unit, v_amount, trim(p_reason), v_entry, auth.uid());
  RETURN jsonb_build_object('amount', v_amount, 'entry_id', v_entry);
END;
$function$;

REVOKE EXECUTE ON FUNCTION accounting.impairment_net(uuid), accounting.carrying_amount(uuid) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION accounting.test_impairment(uuid, uuid, date, numeric, text), accounting.impairment_overview(uuid),
  inventory.nrv_review(uuid, numeric), inventory.write_down_to_nrv(uuid, uuid, numeric, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION accounting.test_impairment(uuid, uuid, date, numeric, text), accounting.impairment_overview(uuid),
  inventory.nrv_review(uuid, numeric), inventory.write_down_to_nrv(uuid, uuid, numeric, date, text) TO authenticated;

NOTIFY pgrst, 'reload schema';
